#global private

using Core, Pixel, Gui, Viewers

func subtitleViewerFixturePath()->String => scopeTestFixturePath("srt/sample.srt")

// Opens a subtitle file and waits for the worker that reads it.
func openCaptions(host: *Testing.HeadlessHost, fileName: string, commandParent: maybe *Wnd = null, infoParent: maybe *Wnd = null)->ViewerSession
{
    let result = openTestViewer(Captions.viewerPlugin(), ref host.root, fileName, commandParent: commandParent, infoParent: infoParent)
    completeViewerBackgroundLoad(host, ref (assume cast(*Captions.Panel, result.view)).load)
    return result
}

// A minimum duration hides short rows, navigation skips them, and explicit reveals restore them.
#test
{
    var host: Testing.HeadlessHost
    host.setup(820, 520)
    var result = openCaptions(ref host, subtitleViewerFixturePath(), commandParent: ref host.root)
    Swag.require(result.collectMatches != null and result.revealMatch != null)
    let view = assume cast(*Captions.Panel, result.view)
    view.dockStyle = .Center
    host.root.applyLayout()

    view.setMinimumCueDuration(2)
    Swag.require(view.sheet.rows.count == view.track!.cueCount() and
                 not view.sheet.rows[0].visible and
                 view.sheet.rows[1].visible and
                 view.track.cueContent(1) == "A second caption\non two lines.")
    Swag.require(view.identity().contains("Cues ≥ 2.00 s"))
    Swag.require(view.navigateCue(true) and view.currentCue == 1 and view.timeButton.text() == "0:02")
    Swag.require(not view.navigateCue(true))

    // Search still covers hidden cues and clears the filter before revealing its result.
    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(result.collectMatches, "first caption", ref matches)
    Swag.require(matches.count == 1 and result.revealMatch(matches[0], "first caption"))
    Swag.require(view.currentCue == 0 and
                 view.minimumCueDuration == 0 and
                 view.sheet.rows[0].visible and
                 view.timeButton.text() == "0:00")

    view.setMinimumCueDuration(2)
    Swag.require(view.currentCue == Swag.U64.Max and view.navigateCue(false) and view.currentCue == 1)
    Swag.require(view.revealCue(0) and view.minimumCueDuration == 0 and view.currentCue == 0)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.identity() == "Sous-titre 1 / 2 · SubRip")
}

// A replacement or cancellation discards already matched cues before they reach shared Find.
#test
{
    let path = Testing.tempFilePath("scope-subtitle-regex-", ".srt")
    defer discard catch File.delete(path)
    var source: String
    for index in 48_u64
    {
        let text = index == 47 ? "é new caption" : "old caption"
        source += Format.toString("%\n00:00:%{02},000 --> 00:00:%{02},000\n%\n\n", index + 1, index, index + 1, text)
    }

    discard expect File.writeAllText(path, source)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let view   = assume cast(*Captions.Panel, window.currentView)
    Swag.require(view.track!.cueCount() == 48)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("(old)")
    Swag.require(window.searchTimer != null and window.searchProgress > 0 and window.searchProgress < 48)
    Swag.require(window.searchMatches.isEmpty() and not window.searchComplete)
    window.cancelSearch()
    Swag.require(window.searchComplete and window.searchCancelled and window.searchMatches.isEmpty())

    window.searchBox.setText("old")
    Swag.require(window.searchTimer != null and window.searchMatches.isEmpty())
    window.searchBox.setText("(new)")
    completeViewerSearch(ref host, window)
    Swag.require(window.searchComplete and not window.searchCancelled and window.searchMatches.count == 1)
    let match = window.searchMatches[0]
    Swag.require(match.major == 47 and match.minor == 0 and match.offset == 3 and match.length == 3)
    Swag.require(view.currentCue == 47 and view.match.offset == 3 and view.match.length == 3)

    window.searchBox.setText("(")
    Swag.require(window.searchComplete and window.searchMatches.isEmpty() and not window.searchBox.isValid())
    Swag.require(window.searchBox.toolTip == appStrings().ui_SearchInvalidRegularExpression)
    var pattern: String
    for _ in 513
    {
        pattern += 'a'_u8
    }

    window.searchBox.setText(pattern)
    Swag.require(window.searchComplete and window.searchMatches.isEmpty() and window.searchBox.isValid())
    Swag.require(window.searchBox.toolTip == appStrings().ui_SearchRegexPatternLimit)
    window.searchBox.setText("(new)")
    completeViewerSearch(ref host, window)
    Swag.require(window.searchMatches.count == 1 and window.searchError.isEmpty())
}

// Multiple cues spend one work budget. A late limit removes earlier tentative matches.
#test
{
    let path = Testing.tempFilePath("scope-subtitle-regex-budget-", ".srt")
    defer discard catch File.delete(path)
    var words: String
    for _ in 40_000
    {
        words += 'x'_u8
    }

    var source: String
    for index in 4_u64
    {
        source += Format.toString("%\n00:00:%{02},000 --> 00:00:%{02},000\nneedle %\n\n", index + 1, index, index + 1, words)
    }

    discard expect File.writeAllText(path, source)
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, true)
    window.showSearch()
    window.setSearchOption(ViewerCommands.RegularExpression)
    window.searchBox.setText("needle")
    completeViewerSearch(ref host, window)
    Swag.require(window.searchComplete and window.searchMatches.isEmpty() and window.searchBox.isValid())
    Swag.require(window.searchCountLabel.text() == "!" and window.searchBox.toolTip == appStrings().ui_SearchRegexWorkLimit)

    window.searchBox.setText("^needle")
    completeViewerSearch(ref host, window)
    Swag.require(window.searchMatches.count == 4 and window.searchError.isEmpty())
    Swag.require(window.searchMatches[3].major == 3 and window.searchMatches[3].offset == 0)
}

// A generated field report exercises an entire WebVTT transcript, metadata blocks and speaker tags.
#test
{
    let fileName = scopeTestFixturePath("vtt/field-notes.vtt")
    var host: Testing.HeadlessHost
    host.setup(820, 520)
    var result = openCaptions(ref host, fileName, commandParent: ref host.root, infoParent: ref host.root)
    let view   = assume cast(*Captions.Panel, result.view)
    view.dockStyle = .Center
    host.root.applyLayout()
    Swag.require(view.identity() == "12 cues · WebVTT" and view.track!.cueCount() == 12)
    Swag.require(view.track!.cueContent(0) == "Good morning from North Basin; the boardwalk is clear today.")
    Swag.require(view.track.cueContent(9) == "Labels match the field sheet. Thanks; mark this station complete.")
    Swag.require(Utf8.contains(view.track.cueContent(11), "field office café"))
    Swag.require(view.sheet.voiceText(0) == "Mara" and
                 view.sheet.voiceText(9) == "Ilya · Mara" and
                 view.sheet.voiceText(1).isEmpty())
    let first = ref view.sheet.rows[0]
    let plain = ref view.sheet.rows[1]
    Swag.require(first.wordsTop == plain.wordsTop + Captions.CueSheet.WordsLeading)
    let match = view.sheet.matchRect(Captions.CueMatch{0, 0, 4})
    Swag.require(match.y == first.top + Captions.CueSheet.RowPadding + first.wordsTop and not match.isEmpty())

    view.revealTime(32)
    Swag.require(view.currentCue == 6 and view.timeButton.text() == "0:30")

    // The rhythm is a direct time navigator, and its click mapping follows the moving window.
    let rhythm = view.rhythm.clientRect()
    let width  = Math.min(Captions.CueSheet.ColumnWidth,
                          Math.max(0, rhythm.width - 2 * Captions.CueSheet.Gutter)) - 2 * Captions.CueSheet.NumberX
    let left   = Math.round((rhythm.width - width) * 0.5)
    let target = 39_f64
    let x      = left + cast(f32, (target - view.rhythm.timeWindowStart()) * cast(f64, width) / 60)
    host.click(view.rhythm.localToSurface(Math.Point{x, rhythm.height * 0.5}))
    Swag.require(view.currentCue == 7 and view.timeButton.text() == "0:36",
                 Format.toString("cue % at % (target %, start %, width %)", view.currentCue, view.timeButton.text(), target, view.rhythm.timeWindowStart(), width))
}

// Shift selection keeps cue indexes stable and copies the selected cues with their times.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-cues-selection-", ".srt")
    defer discard catch File.delete(fileName)
    var source: String
    source += "1\n00:00:01,000 --> 00:00:02,000\nFirst\n\n"
    source += "2\n00:00:03,000 --> 00:00:04,000\nSecond\n\n"
    source += "3\n00:00:05,000 --> 00:00:06,000\nThird\n"
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    var result = openCaptions(ref host, fileName)
    let view   = assume cast(*Captions.Panel, result.view)
    view.setCurrentCue(0)
    view.sheet.setFocus()
    host.keyPress(.Down, .Shift)
    Swag.require(view.currentCue == 1)
    Swag.require(view.selectedCueCount() == 2)
    let selected = "1\n00:00:01,000 --> 00:00:02,000\nFirst\n2\n00:00:03,000 --> 00:00:04,000\nSecond"
    Swag.require(view.selectedCuesText() == selected)
    if Clipboard.isFake()
    {
        view.copySelectedCues()
        Swag.require(Clipboard.getString() == selected)
    }

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.sheet.toolTip == Captions.texts().ui_SelectCuesHint)
    var results = Testing.lensResults("")
    var entries = Viewer.LensEntries.create(ref results, "Subtitles", host.theme)
    view.describeLens(ref entries)
    var localizedCopy = false
    for ref entry in results.sections[0]!.entries where entry.title == Captions.texts().ui_CopySelectedCues
    {
        localizedCopy = true
    }

    Swag.require(localizedCopy)
    var normalizedCopy   = false
    var normalizedExport = false
    for ref entry in results.sections[0]!.entries
    {
        if entry.title == Captions.texts().ui_CopyNormalized
        {
            normalizedCopy = true
        }

        if entry.title == Captions.texts().ui_ExportNormalized
        {
            normalizedExport = true
        }
    }

    Swag.require(normalizedCopy and normalizedExport)
}

// Normalized export is deterministic SubRip and reports decoded omissions.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-cues-normalize-", ".vtt")
    defer discard catch File.delete(fileName)
    const CueSource = "cue-west-bank\r\n00:00:01.000 --> 00:00:02.500 align:start\r\n<v Narrator><b>Café</b> &amp; report\r\nÇa va 👋?</v>"
    var source: String
    source += "WEBVTT\n\nbroken-id\n00:00:xx.000 --> 00:00:03.000\nBroken\n\n"
    source += CueSource
    source += "\r\n"
    discard expect File.writeAllText(fileName, source)
    let destination = Gui.Testing.tempFilePath("scope-cues-normalized-", ".srt")
    defer discard catch File.delete(destination)

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    var result     = openCaptions(ref host, fileName)
    let view       = assume cast(*Captions.Panel, result.view)
    let normalized = "1\n00:00:01,000 --> 00:00:02,500\nCafé & report\nÇa va 👋?\n\n"
    Swag.require(view.sheet.voiceText(0) == "Narrator")
    Swag.require(view.revealCue(0) and
                 view.track!.cueSourceLine(0) == 7 and
                 view.track!.cueSourceBlock(0) == CueSource)
    let information = InfoSheet.create(ref host.root)
    view.describeInformation(information)
    Swag.require(Utf8.contains(information.text(), "Cue Records Skipped\n1"), information.text())
    let details = view.cueDetails(0)
    Swag.require(Utf8.contains(details, "Cue 1 · 00:00:01,000–00:00:02,500") and
                 Utf8.contains(details, "Reading speed · 14.00 characters/s\nUnicode code points · 21 in 1.500 s, excluding controls.") and
                 Utf8.contains(details, "Authored identifier\ncue-west-bank\n\nAuthored timing settings\nalign:start\n\nCafé & report\nÇa va 👋?"),
                 details)
    if Clipboard.isFake()
    {
        host.clickModalButtonWhenShown(Dialog.BtnOk)
        view.inspectCurrentCueSource()
        Swag.require(host.autoHandled and Clipboard.getString() == CueSource, Clipboard.getString())
        view.copyCurrentCue()
        Swag.require(Clipboard.getString() == "Café & report\nÇa va 👋?")
    }

    Swag.require((expect view.normalizedTranscript()) == normalized)
    let loss = view.normalizationLossSummary()
    Swag.require(Utf8.contains(loss, "WebVTT") and
                 Utf8.contains(loss, "SubRip") and
                 Utf8.contains(loss, "skipped 1 malformed or empty cue records") and
                 Utf8.contains(loss, "identifiers") and
                 Utf8.contains(loss, "voice annotations"),
                 loss)
    expect view.exportNormalizedTranscriptTo(destination)
    Swag.require((expect File.readAllText(destination)) == normalized)

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    let frenchDetails = view.cueDetails(0)
    Swag.require(Utf8.contains(frenchDetails, "Vitesse de lecture · 14.00 caractères/s"), frenchDetails)
    let frenchLoss = view.normalizationLossSummary()
    Swag.require(Utf8.contains(frenchLoss, "identifiants") and Utf8.contains(frenchLoss, "a ignoré 1 entrées malformées ou vides"), frenchLoss)
    let frenchInformation = InfoSheet.create(ref host.root)
    view.describeInformation(frenchInformation)
    Swag.require(Utf8.contains(frenchInformation.text(), "Entrées de sous-titres ignorées\n1"), frenchInformation.text())
}

// Go-to-time reads the time as the lens does, from the start of the track and without an end: it
// accepts its documented forms and rejects values that only look like timestamps.
#test
{
    func dialogSeconds(text: string)->f64 => Viewer.parseTimeAddress(text, 0, Swag.F64.Max)
    Swag.require(dialogSeconds("90") == 90 and dialogSeconds("1:30") == 90)
    Swag.require(dialogSeconds("1:02:03.5") == 3_723.5 and dialogSeconds("100:00:00") == 360_000)
    for text in ["", "1:", "1:2:3:4", "-1", "NaN", "Infinity", "1e308:00", "1:60", "1:99", "1.5:30"]
    {
        Swag.require(dialogSeconds(text) < 0, text)
    }
}

// The cues read as a list: the keyboard moves through them, the readings say the current one, and
// the search finds and marks words inside them.
#test
{
    var host: Testing.HeadlessHost
    host.setup(820, 520)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    let fileName = subtitleViewerFixturePath()
    var result   = openCaptions(ref host, fileName, commandParent: ref host.root, infoParent: ref host.root)
    Swag.require(result.view != null and result.commands == null and result.info != null)
    Swag.require(result.collectMatches != null and
                 result.revealMatch != null and
                 result.searchBounds != null and
                 result.clearSearch != null)

    let view = assume cast(*Captions.Panel, result.view)
    view.dockStyle = .Center
    host.root.applyLayout()
    Swag.require(view.track!.cueCount() == 2 and view.currentCue == Swag.U64.Max)
    Swag.require(view.identity() == "2 cues · SubRip" and view.timeButton.text() == "0:06")

    view.sheet.setFocus()
    host.keyPress(.PageDown, .Control)
    Swag.require(view.currentCue == 0 and
                 view.cuePosition() == "Cue 1 / 2" and
                 view.timeButton.text() == "0:00")
    host.keyPress(.Down)
    Swag.require(view.currentCue == 1 and view.timeButton.text() == "0:02")
    host.keyPress(.Down)
    Swag.require(view.currentCue == 1)
    host.keyPress(.Home)
    Swag.require(view.currentCue == 0)
    host.keyPress(.End, .Control)
    Swag.require(view.currentCue == 1)

    // The words of a cue wrap at their own line breaks, and a match is marked on its words.
    Swag.require(view.sheet.rows[1].lines.count == 2)
    var matches: Array!{Viewer.SearchMatch}
    collectViewerMatches(result.collectMatches, "second", ref matches)
    Swag.require(matches.count == 1 and matches[0].major == 1)
    view.currentCue = 0
    Swag.require(result.revealMatch(matches[0], "second") and view.currentCue == 1)
    var bounds: Math.Rectangle
    Swag.require(result.searchBounds(matches[0], ref bounds) and not bounds.isEmpty())
    result.clearSearch()
    Swag.require(not result.searchBounds(matches[0], ref bounds))

    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.cuePosition() == Format.toString(Captions.texts().ui_CuePosition, 2, 2).toString())
    Swag.require(view.timeButton.toolTip == Captions.texts().ui_GoToTime)
}

// A colon in the lens goes to the cue on screen at an instant, or to a cue by its number; the lens
// copies the current cue or the whole dialogue without its times.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, subtitleViewerFixturePath(), false)
    let view   = assume cast(*Captions.Panel, window.instances[window.activeChoiceIndex].view)

    window.lens.open(":0:03")
    host.finishAnimations()
    let times = unwrap window.lens.results.sections[0]
    Swag.require(times.entries[0].title == Format.toString(appStrings().lens_GoToTime, "0:03"), times.entries[0].title)
    let arguments = CommandLine.argumentViews(times.entries[0].arguments.toSlice())
    window.sendCommandEvent(times.entries[0].commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(view.currentCue == 1)

    // The first cue ends at 2 s, exclusively: that instant and the gap after it lead to the second.
    view.revealTime(1.99)
    Swag.require(view.currentCue == 0)
    view.revealTime(2.0)
    Swag.require(view.currentCue == 1)

    window.lens.open(":1")
    host.finishAnimations()
    var found = false
    for ref entry in window.lens.results.sections[0]!.entries where entry.title == Format.toString(Captions.texts().ui_GoToCueNumber, 1)
    {
        Swag.require(entry.lead == "1" and entry.commandId() == "scope.subtitle.goToCue")
        let cueArguments = CommandLine.argumentViews(entry.arguments.toSlice())
        window.sendCommandEvent(entry.commandId(), cueArguments.toSlice())
        found = true
    }

    window.lens.close()
    host.finishAnimations()
    Swag.require(found and view.currentCue == 0)

    Swag.require(view.dialogueText() == "The first caption.\n\nA second caption\non two lines.", view.dialogueText())
    if Clipboard.isFake()
    {
        view.copyCurrentCue()
        Swag.require(Clipboard.getString() == "The first caption.", Clipboard.getString())
    }
}

// The information sheet gives the timing a subtitler checks: how many cues start before the one
// before them has ended, and the shortest time a cue stays on screen.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-cues-timing-", ".srt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "1\n00:00:01,000 --> 00:00:04,000\nOne\n\n2\n00:00:03,500 --> 00:00:03,900\nTwo\n\n3\n00:00:05,000 --> 00:00:06,000\nThree\n")

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let view   = assume cast(*Captions.Panel, window.instances[window.activeChoiceIndex].view)
    let sheet  = InfoSheet.create(ref host.surfaceWnd)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(Utf8.contains(text, "Overlapping cues\n1") and Utf8.contains(text, "Shortest cue\n0.40 s"), text)
}

// The ruler groups connected overlap chains but separates ranges that only touch at an exclusive end.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-cues-overlap-groups-", ".srt")
    defer discard catch File.delete(fileName)
    var source: String
    source += "1\n00:00:01,000 --> 00:00:04,000\nOne\n\n"
    source += "2\n00:00:02,000 --> 00:00:03,000\nNested\n\n"
    source += "3\n00:00:03,500 --> 00:00:05,000\nChain\n\n"
    source += "4\n00:00:05,000 --> 00:00:06,000\nTouches end\n\n"
    source += "5\n00:00:08,000 --> 00:00:10,000\nLater one\n\n"
    source += "6\n00:00:09,000 --> 00:00:11,000\nLater two\n"
    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    var result = openCaptions(ref host, fileName)
    let view   = assume cast(*Captions.Panel, result.view)
    Swag.require(view.loaded.overlapGroups.count == 2)
    Swag.require(view.loaded.overlapGroups[0].firstCue == 0 and
                 view.loaded.overlapGroups[0].endCue == 3 and
                 view.loaded.overlapGroups[0].start == 1 and
                 view.loaded.overlapGroups[0].end == 5)
    Swag.require(view.loaded.overlapGroups[1].firstCue == 4 and
                 view.loaded.overlapGroups[1].endCue == 6 and
                 view.loaded.overlapGroups[1].start == 8 and
                 view.loaded.overlapGroups[1].end == 11)
    Swag.require(view.rhythm.toolTip == Captions.texts().ui_OverlapMarkerHint)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.rhythm.toolTip == Captions.texts().ui_OverlapMarkerHint)
}

// The words of a cue wrap greedily between words: every line fits the column, and the next word
// would not have.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-cues-wrap-", ".srt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "1\n00:00:01,000 --> 00:00:04,000\nThe ferry left the harbour at dusk and nobody on the pier could say where it was bound that night\n")

    var host: Testing.HeadlessHost
    host.setup(560, 400)
    var result = openCaptions(ref host, fileName, commandParent: ref host.root, infoParent: ref host.root)
    let view   = assume cast(*Captions.Panel, result.view)
    view.dockStyle = .Center
    host.root.applyLayout()

    let sheet = view.sheet
    let font  = sheet.wordsFont()
    let width = Math.max(1, sheet.column().width - sheet.wordsOrigin.x - Captions.CueSheet.WordsRight)
    let words = view.track!.cueContent(0)
    let row   = ref sheet.rows[0]
    Swag.require(row.lines.count > 1 and
                 sheet.wordsOrigin.x > Captions.CueSheet.TimesX and
                 sheet.wordsOrigin.y == 0)
    for line, index in row.lines
    {
        Swag.require(Painter.measureString(words[line.start until line.end], font).width <= width)
        if index + 1 == row.lines.count
        {
            break
        }

        var next = row.lines[index + 1].start
        while next < words.count and words[next] != ' '
        {
            next += 1
        }

        Swag.require(words[line.end] == ' ' and Painter.measureString(words[line.start until next], font).width > width)
    }
}

// Scrolled down a long list, the row the view cuts at its top is still written: the current cue
// there stands on the selection ground, and the next cue made current does not.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-cues-scroll-", ".srt")
    defer discard catch File.delete(fileName)
    var source: String
    for index in 40
    {
        source += Format.toString("%\n00:%{02}:00,000 --> 00:%{02}:30,000\nCue %\n\n", index + 1, index, index, index + 1)
    }

    discard expect File.writeAllText(fileName, source)

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    var result = openCaptions(ref host, fileName, commandParent: ref host.root, infoParent: ref host.root)
    let view   = assume cast(*Captions.Panel, result.view)
    view.dockStyle = .Center
    host.root.applyLayout()

    let sheet = view.sheet
    let row   = ref sheet.rows[20]
    let point = sheet.localToSurface(Math.Point{sheet.column().x + 8, row.height * 0.25})

    func groundAt(host: *Testing.HeadlessHost, view: *Captions.Panel, cue: u64, top: f32, point: Math.Point)->u32
    {
        view.setCurrentCue(cue)
        view.scroll.setScrollPos(0, top)
        var image = host.render()
        return image.pixelColor(cast(s32, point.x), cast(s32, point.y)).argb
    }

    let top = row.top + row.height * 0.5
    Swag.require(sheet.rows.count == 40 and top + sheet.clientRect().height < view.scroll.scrollSize.y)
    Swag.require(groundAt(ref host, view, 20, top, point) != groundAt(ref host, view, 21, top, point))
}

// The Go to Time box offers the start of the current cue as the clocks spell it, so accepting it
// as offered keeps the reader on that cue.
#test
{
    let fileName = Gui.Testing.tempFilePath("scope-cues-goto-", ".srt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "1\n00:00:01,000 --> 00:00:02,000\nOne\n\n2\n00:00:05,000 --> 00:00:07,000\nTwo\n")

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fileName, false)
    let view   = assume cast(*Captions.Panel, window.instances[window.activeChoiceIndex].view)
    Swag.require(view.revealCue(1))
    host.clickModalButtonWhenShown(Dialog.BtnOk)
    view.promptGoToTime()
    Swag.require(host.autoHandled and view.currentCue == 1)
}

// Wrapping a cue by bisection gives the lines of a measure at every word, whatever its spaces, and
// a cue already measured is not measured again.
#test
{
    // The straightforward rule: grow the line one word at a time and break at the last space.
    func wrapWordByWord(words: string, font: *Font, width: f32)->Array!{Captions.CueLine}
    {
        var result:    #returntype
        var lineStart: u64
        var lastBreak = Swag.U64.Max
        for scan in words.count
        {
            if words[scan] == '\n'
            {
                result.add({lineStart, scan})
                lineStart = scan + 1
                lastBreak = Swag.U64.Max
                continue
            }

            if words[scan] == ' '
            {
                lastBreak = scan
            }

            let wordEnd = words[scan] == ' ' or
                          scan + 1 == words.count or
                          words[scan + 1] == ' ' or
                          words[scan + 1] == '\n'
            if wordEnd and
               lastBreak != Swag.U64.Max and
               Painter.measureString(words[lineStart until scan + 1], font).width > width
            {
                result.add({lineStart, lastBreak})
                lineStart = lastBreak + 1
                lastBreak = Swag.U64.Max
            }
        }

        result.add({lineStart, words.count})
        return result
    }

    let path = Testing.tempFilePath("scope-subtitle-wrap-", ".srt")
    defer discard catch File.delete(path)
    var long: String
    for index in 150
    {
        long += Format.toString("word% i  ", index * index)
    }

    let cues = ["Short", "Two lines\nof plain dialogue that goes on for a while", "Unbreakablewordthatisfarwiderthanthecolumn", "A Unbreakablewordthatisfarwiderthanthecolumn b", "Several   spaces    between   the     words", long.toString()]
    var source: String
    for words, index in cues
    {
        source += Format.toString("%\n00:00:%{02},000 --> 00:00:%{02},000\n%\n\n", index + 1, index, index + 1, words)
    }

    discard expect File.writeAllText(path, source)
    var host: Testing.HeadlessHost
    host.setup(820, 520)
    let result = openCaptions(ref host, path, commandParent: ref host.root)
    let sheet  = (assume cast(*Captions.Panel, result.view)).sheet
    let track  = unwrap sheet.panel.track
    Swag.require(track.cueCount() == cues.count)

    // A page with no width yet lays nothing out.
    sheet.resize(600, 400)
    sheet.relayout()
    Swag.require(sheet.rows.count == cues.count and sheet.isLaidOut())

    // A new height places no row again: a long track keeps the rows it has.
    let marked = sheet.rows[0].top
    sheet.rows[0].top += 1
    sheet.resize(600, 300)
    Swag.require(sheet.rows[0].top == marked + 1)
    sheet.resize(590, 300)
    Swag.require(sheet.rows[0].top == marked)
    sheet.resize(0, 400)
    sheet.relayout()
    Swag.require(sheet.rows.isEmpty())
    for width in [1.0_f32, 40, 90, 175, 333, 700, 2_000]
    {
        for index in track.cueCount()
        {
            var row: Captions.CueRow
            sheet.wrapCue(index, width, ref row)
            let expected = wrapWordByWord(track.cueContent(index), sheet.wordsFont(), width)
            Swag.require(row.lines.count == expected.count)
            for line, at in expected
            {
                Swag.require(row.lines[at].start == line.start and row.lines[at].end == line.end)
            }
        }
    }

    var row: Captions.CueRow
    sheet.wrapCue(1, 90, ref row)
    Swag.require(row.lines.count > 2 and row.natural > 90 and row.natural < 2_000)
    row.natural = 90
    sheet.wrapCue(1, 90, ref row)
    Swag.require(row.lines.count == 2)
}

// A WebVTT cue that starts before the one written above it is reported with its source line,
// though the list shows the cues by start time.
#test
{
    let fileName = Testing.tempFilePath("scope-cues-disorder-", ".vtt")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nFirst\n\n00:00:09.000 --> 00:00:10.000\nLast in time\n\n00:00:05.000 --> 00:00:06.000\nWritten late\n")

    var host: Testing.HeadlessHost
    host.setup(820, 520)
    var result      = openCaptions(ref host, fileName)
    let view        = assume cast(*Captions.Panel, result.view)
    let information = InfoSheet.create(ref host.root)
    view.describeInformation(information)
    Swag.require(view.track!.cueContent(1) == "Written late")
    Swag.require(Utf8.contains(information.text(), "Cues Written Out of Order\n1 · first at line 9"), information.text())
}
