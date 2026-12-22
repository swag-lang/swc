#global internal
#global namespace Viewers.Hex

using Core, Pixel, Gui

// Describes the raw byte viewer to the host.
//
// It answers for every file, so a format nothing else reads is still openable.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "hex"
        .staticName   = "Hexadecimal"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Hex)
        .create       = ref createViewer
        .readsContent = true
        .smokeFixture = "hex/sample.hex"
        .addSelectors("*")
    }

    return result
}

private
{
    const RowWidthCount = 5_u32
    const NavigationHistoryLimit = 64_u64

    // The page: the air before the grid's offsets on a wide window, the height of the tabs over
    // the grid, and the floating inspector — its width, its distance from the window's edges, and
    // the narrowest window that leaves the grid sixteen bytes beside it.
    const PageInset      = 84.0
    const TabsHeight     = 48.0
    const InspectorWidth = 380.0
    const InspectorGap   = 24.0
    const InspectorTop   = 4.0
    const WideWidth      = 1120.0

    // Fields of one structure the inspector lists at most, around the one the caret stands on.
    const FieldLimit = 8_u64
}

// What the background load hands to the view: the file, its first window resident, and what the
// binary readers recognized in it.
struct Loaded
{
    document:    Document
    structure:   Structure
    fileVersion: File.Version
}

// Opens `fileName`, makes its first window resident and reads its structure, outside the GUI thread.
private func loadDocument(fileName: string)->Loaded fail
{
    var before: File.Version
    catch { before = try File.version(fileName) }

    var result: #returntype
    if not result.document.open(fileName)
    {
        fail InvalidFormatError{Errors.mkString(result.document.failureReason)}
    }

    if not result.document.openWindowStream(fileName)
    {
        fail InvalidFormatError{Errors.mkString(result.document.failureReason)}
    }

    let resident = Math.min(result.document.fileSize, WindowSize)
    if resident and not result.document.ensure(0, resident)
    {
        fail InvalidFormatError{Errors.mkString(result.document.failureReason)}
    }

    result.structure = Structure.read(fileName)

    // The live reader reopens the path. Only retain a revision that brackets its initial reads.
    catch
    {
        let after = try File.version(fileName)
        if before.sameVersion(after)
        {
            result.fileVersion = after
        }
    }

    return result
}

// Reads `bytes` as one unsigned scalar, in the byte order `bigEndian` names.
func readScalar(bytes: [..] const u8, bigEndian: bool)->u64
{
    var result = 0_u64
    for index in bytes.count
    {
        let position = bigEndian ? index : bytes.count - 1 - index
        result = (result << 8) | bytes[position]
    }

    return result
}

// Reads signed packed decimal with a trailing C/F positive or D negative sign nibble.
func readPackedBcd(bytes: [..] const u8)->String
{
    if bytes.count < 2 or bytes.count > 8
    {
        return String.from(texts().ui_ReadingInvalid)
    }

    const Digits = "0123456789"
    let sign = bytes[bytes.count - 1] & 0x0F
    if sign != 0x0C and sign != 0x0D and sign != 0x0F
    {
        return String.from(texts().ui_ReadingInvalid)
    }

    var result: String
    if sign == 0x0D
    {
        result.append('-'_rune)
    }

    for index in bytes.count
    {
        let byte = bytes[index]
        let high = byte >> 4
        if high > 9
        {
            return String.from(texts().ui_ReadingInvalid)
        }

        result.append(cast(rune, Digits[high]))

        if index + 1 < bytes.count
        {
            let low = byte & 0x0F
            if low > 9
            {
                return String.from(texts().ui_ReadingInvalid)
            }

            result.append(cast(rune, Digits[low]))
        }
    }

    return result
}

// Reads the packed little-endian date and time used by FAT directory entries.
func readFatDateTime(bytes: [..] const u8)->String
{
    if bytes.count < 4
    {
        return String.from(texts().ui_ReadingInvalid)
    }

    let date  = readScalar(bytes[until 2], false)
    let time  = readScalar(bytes[2 until 4], false)
    let value = Time.DateTime{cast(u16, 1980 + ((date >> 9) & 0x7F)),
                              cast(u16, (date >> 5) & 0x0F),
                              cast(u16, date & 0x1F),
                              cast(u16, (time >> 11) & 0x1F),
                              cast(u16, (time >> 5) & 0x3F),
                              cast(u16, (time & 0x1F) * 2), 0}
    if not value.isValid()
    {
        return String.from(texts().ui_ReadingInvalid)
    }

    return value.toString(.DateTimeIso)
}

// Converts a little-endian FILETIME to UTC while rejecting dates beyond the calendar range.
func readFileTime(bytes: [..] const u8)->String
{
    if bytes.count < 8
    {
        return String.from(texts().ui_ReadingInvalid)
    }

    const FileTimeEpoch = 504911232000000000_u64
    const MaxFileTime   = 2650467743999999999_u64
    let ticks = readScalar(bytes[until 8], false)
    if ticks > MaxFileTime
    {
        return String.from(texts().ui_ReadingInvalid)
    }

    let dateTime = Time.Timestamp.fromTicks(ticks + FileTimeEpoch).toDateTime()
    var result   = dateTime.toString(.DateTimeIsoMs)
    result.append('Z'_rune)
    return result
}

// Converts one IEEE-754 binary16 value to binary32 without relying on host-specific half types.
func float16ToFloat(value: u16)->f32
{
    let sign     = cast(u32, value & 0x8000_u16) << 16
    let exponent = (value >> 10) & 0x1F_u16
    var fraction = cast(u32, value & 0x03FF_u16)
    var bits     = sign
    if exponent == 0
    {
        if fraction
        {
            var exponent32 = 113_u32
            while (fraction & 0x400) == 0
            {
                fraction   <<= 1
                exponent32 -= 1
            }

            fraction &= 0x3FF
            bits     |= exponent32 << 23 | fraction << 13
        }
    }
    else if exponent == 0x1F
    {
        bits |= 0x7F800000 | fraction << 13
    }
    else
    {
        bits |= (cast(u32, exponent) + 112) << 23 | fraction << 13
    }

    return cast #bit (f32, bits)
}

enum VarintState
{
    Incomplete
    Invalid
    Valid
}

struct VarintRead
{
    state: VarintState
    value: u64
}

// Decodes one unsigned LEB128 value, rejecting values that need more than 64 bits.
func readUleb128(bytes: [..] const u8)->VarintRead
{
    var result: #returntype
    let count = Math.min(bytes.count, 10)
    for index in count
    {
        let byte    = bytes[index]
        let payload = cast(u64, byte & 0x7F)
        if index == 9 and payload > 1
        {
            result.state = .Invalid
            return result
        }

        result.value |= payload << (index * 7)
        if not (byte & 0x80)
        {
            result.state = .Valid
            return result
        }
    }

    result.state = bytes.count >= 10 ? .Invalid : .Incomplete
    return result
}

// Decodes one signed LEB128 value, including its sign extension and 64-bit terminal byte rules.
func readSleb128(bytes: [..] const u8)->VarintRead
{
    var result: #returntype
    let count = Math.min(bytes.count, 10)
    for index in count
    {
        let byte    = bytes[index]
        let payload = cast(u64, byte & 0x7F)
        let shift   = index * 7
        if index == 9 and payload != 0 and payload != 0x7F
        {
            result.state = .Invalid
            return result
        }

        result.value |= payload << shift
        if not (byte & 0x80)
        {
            let usedBits = shift + 7
            if usedBits < 64 and (byte & 0x40)
            {
                result.value |= Swag.U64.Max << usedBits
            }

            result.state = .Valid
            return result
        }
    }

    result.state = bytes.count >= 10 ? .Invalid : .Incomplete
    return result
}

// Hexadecimal view of any file, whatever its size.
//
// The view owns the grid the bytes are read in and the compact command group the host places in
// its action bar. Everything below streams — no part of this view ever holds more than one window
// of the file.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late
    {
        goToButton:        *IconButton
        copyBytesButton:   *IconButton
        copyFormatsButton: *IconButton
        analysisButton:    *IconButton
        optionsButton:     *IconButton
        analysisView:      *AnalysisView
        grid:              *GridView
        tabs:              *StructureTabs
        inspector:         *FloatingPanel
        inspectorView:     *InspectorView
    }

    zoomLabel: maybe *IconButton
    built:     bool     // Whether every part the page places exists.

    // How the bytes are laid out and read, as the options chose it.
    rowWidthIndex:   u32      // Zero fits the window; otherwise 8, 16, 32 or 64 bytes per row.
    valueWidthIndex: u32      // One, two, four or eight bytes per value.
    formatIndex:     u32      // Hexadecimal, unsigned, signed, or float for the wide values.
    bigEndian:       bool     // Whether multi-byte values read their most significant byte first.

    searchPattern:         SearchPattern
    bookmarkOffset:        u64
    hasBookmark:           bool     // One session-local byte offset; set after the lens stores it.
    baseAddress:           u64      // Virtual address mapped to file offset zero for Go To expressions.
    navigationHistory:     Array!{u64}
    navigationIndex:       u64 = Swag.U64.Max
    navigatingHistory:     bool
    analysis:              AnalysisOperation
    syncingAnalysisToggle: bool
    analysisTimer:         maybe *Timer     // Refreshes the progress of a running analysis.
    fileName:              String
    fileVersion:           File.Version
    details:               String
    structure:             Structure     // What the binary readers recognized; the tabs and the inspector read it.
    load:                  Viewer.BackgroundLoad!{Loaded}
    encoded:               Array!{u8}
    services:              Viewer.HostServices
    failureReason:         String
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.hex.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .analysisTimer
        {
            evt.accepted = false
            return
        }

        .analysisView.setProgress(.analysis.progress())
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .analysis.claim(evt)
        {
            .stopTimer(ref .analysisTimer)
            var result = .analysis.finish()
            .analysisView.publish(ref result)
            .analysisButton.enable(.grid.doc.fileSize != 0)
            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var loaded: Loaded
        .failureReason = .load.finish(ref loaded)
        if not .failureReason.isEmpty()
        {
            .services.failed(me, .failureReason)
            return
        }

        .fileVersion = loaded.fileVersion
        .grid.exchangeDocument(ref loaded.document)
        .grid.doc.reportFailure = func|view = me|(reason) { view.services.failed(view, reason) }

        // A recognized format says in which order its numbers are written, so the values read that
        // way from the start.
        .structure = #move loaded.structure
        .tabs.setStructure(ref .structure)
        if not .structure.formatName.isEmpty()
        {
            .setBigEndian(.structure.bigEndian)
        }

        .layoutPage()
        .applyLayout()
        .grid.refreshLayout()
        .refreshInspector()
        .analysisButton.enable(.grid.doc.fileSize != 0)
        .goToButton.enable(.grid.doc.fileSize != 0)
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

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        // The panel is sized while it is created, before the parts it places exist.
        if .built
        {
            .layoutPage()
        }
    }
}

impl Panel
{
    // Adds an explicit destination to the bounded offset history, preserving the current position
    // as a return point and dropping any forward branch after a new visit.
    private mtd recordNavigation(offset, from: u64)
    {
        if .navigatingHistory or offset >= .grid.doc.fileSize
        {
            return
        }

        if not .navigationHistory.count
        {
            .navigationHistory.add(from)
            .navigationIndex = 0
        }
        else if .navigationIndex < .navigationHistory.count and .navigationHistory[.navigationIndex] != from
        {
            .navigationHistory.resize(.navigationIndex + 1)
            .navigationHistory.add(from)
            .navigationIndex = .navigationHistory.count - 1
        }

        if .navigationIndex < .navigationHistory.count and .navigationHistory[.navigationIndex] == offset
        {
            return
        }

        if .navigationIndex != Swag.U64.Max and .navigationIndex + 1 < .navigationHistory.count
        {
            .navigationHistory.resize(.navigationIndex + 1)
        }

        .navigationHistory.add(offset)
        .navigationIndex = .navigationHistory.count - 1

        if .navigationHistory.count > NavigationHistoryLimit
        {
            .navigationHistory.remove(0, .navigationHistory.count - NavigationHistoryLimit)
            .navigationIndex = .navigationHistory.count - 1
        }
    }

    // Reveals an explicit destination and optionally selects its byte range.
    private mtd navigateTo(offset, length: u64, selectRange = false)->bool
    {
        if offset >= .grid.doc.fileSize
        {
            return false
        }

        let previous = .grid.caret
        if selectRange
        {
            .grid.selectRange(offset, length)
        }
        else if length
        {
            if not .grid.revealRange(offset, length)
            {
                return false
            }
        }
        else
        {
            .grid.moveCaret(offset, false, center: true)
        }

        .recordNavigation(offset, previous)
        .grid.setFocus()
        return true
    }

    // Returns to a preceding or following explicit byte offset.
    mtd navigateHistory(direction: s32)->bool
    {
        if .navigationIndex == Swag.U64.Max
        {
            return false
        }

        let next = cast(s64, .navigationIndex) + direction
        if next < 0 or next >= cast(s64, .navigationHistory.count)
        {
            return false
        }

        .navigatingHistory = true
        defer .navigatingHistory = false
        .navigationIndex = cast(u64, next)
        .grid.moveCaret(.navigationHistory[.navigationIndex], false, center: true)
        .grid.setFocus()
        return true
    }

    // Stops the background load and analysis, and reports whether the view can be destroyed.
    //
    // A false result means a worker still borrows the view; the host polls again.
    mtd retire()->bool
    {
        if not .load.retire() or not .analysis.retire() or not .grid.windowLoad.retire()
        {
            return false
        }

        .stopTimer(ref .analysisTimer)
        return true
    }

    private mtd analysisRange()->{range: AnalysisRange, selection: bool}
    {
        var result: #returntype
        result.selection = .grid.hasSelection()
        result.range     = result.selection ?
                           AnalysisRange{.grid.selectionStart(), .grid.selectionLength()} :
                           AnalysisRange{0, .grid.doc.fileSize}
        return result
    }

    // Shows the analysis panel and analyzes the selection, or the whole file when only the caret is set.
    //
    // An analysis already running keeps going; the panel only shows it again.
    mtd startAnalysis()
    {
        if .analysis.started
        {
            .analysisView.show()
            .applyLayout()
            return
        }

        if not .grid.doc.fileSize
        {
            return
        }

        .setAnalysisChecked(true)
        let target = .analysisRange()
        .startAnalysisRange(target.range, target.selection)
    }

    private mtd startAnalysisRange(range: AnalysisRange, selection: bool)
    {
        .analysisView.show()
        .analysisView.begin(range, selection, .grid.offsetDigits)
        .applyLayout()
        .analysis.start(.fileName, range, me, .analysisView.algorithms)
        .analysisTimer = .addTimer(Viewer.BackgroundPollInterval)
    }

    private mtd setAnalysisChecked(checked: bool)
    {
        if .analysisButton.isChecked == checked
        {
            return
        }

        .syncingAnalysisToggle = true
        defer .syncingAnalysisToggle = false
        .analysisButton.setChecked(checked)
        .analysisButton.sigCheckedChanged.call(.analysisButton)
    }

    // Hides the analysis panel, clears its toggle and cancels a running analysis.
    mtd closeAnalysis()
    {
        .setAnalysisChecked(false)
        if .analysis.started
        {
            .analysis.cancel()
            .analysisButton.enable(false)
        }

        .analysisView.hide()
        .applyLayout()
        .grid.setFocus()
    }

    // The grouping each entry of the width and format menus selects: one row per width, one column
    // per format (hexadecimal, unsigned, signed, float). The two narrow widths offer no float, so
    // their last column falls back to hexadecimal.
    const Groupings: [4, 4] Grouping = [[.Bytes, .Unsigned8, .Signed8, .Bytes],
                                        [.Hex16, .Unsigned16, .Signed16, .Hex16],
                                        [.Hex32, .Unsigned32, .Signed32, .Float32],
                                        [.Hex64, .Unsigned64, .Signed64, .Float64]]

    mtd selectedGrouping()->Grouping => Groupings[.valueWidthIndex, .formatIndex]

    // Reports how many representations the selected value width offers: the two narrow widths have no float.
    mtd formatCount()->u32 => .valueWidthIndex >= 2 ? 4 : 3

    // Reads `index` bytes at a time: one, two, four or eight.
    mtd setValueWidth(index: u32)
    {
        Swag.assert(index < 4)
        .valueWidthIndex = index
        if .formatIndex >= .formatCount()
        {
            .formatIndex = 0
        }

        .grid.setGrouping(.selectedGrouping())
    }

    // Spells each value as hexadecimal, unsigned, signed or, for the wide values, float.
    mtd setFormat(index: u32)
    {
        Swag.assert(index < .formatCount())
        .formatIndex = index
        .grid.setGrouping(.selectedGrouping())
    }

    mtd setBigEndian(bigEndian: bool)
    {
        .bigEndian = bigEndian
        .grid.setBigEndian(bigEndian)
    }

    // Lays the bytes out to fit the window at index zero, or eight times two to the `index - 1` per row.
    mtd setRowWidth(index: u32)
    {
        Swag.assert(index < RowWidthCount)
        .rowWidthIndex = index
        if not index
        {
            .grid.setBytesPerRow(0, true)
        }
        else
        {
            .grid.setBytesPerRow(4_u64 << index, false)
        }
    }

    // Rebuilds what follows the language, keeping every choice, then republishes the details.
    mtd retranslate()
    {
        .goToButton.toolTip        = texts().ui_GoTo
        .copyBytesButton.toolTip   = texts().ui_CopyBytes
        .copyFormatsButton.toolTip = texts().ui_CopyFormats
        .optionsButton.toolTip     = appStrings().ui_Options
        .analysisButton.toolTip    = texts().ui_AnalysisTip
        .analysisView.retranslate()
        .grid.invalidate()
        .refreshInspector()
    }

    // Gives the lens the commands, the options and the zoom of the byte view.
    mtd describeLens(entries: *Viewer.LensEntries)
    {
        .describeReadingCommands(entries)
        Viewer.describeZoomPresets(entries, "scope.hex.setZoom", .zoomPercent(), me, func(view, percent) { view.setZoomPercent(percent) })
        entries.addPositionCommand("scope.hex.copyReading",
                                   texts().ui_CopyValue,
                                   .Copy,
                                   func|view = me|(position)
                                   {
                                       let index = catch StrConv.toU64(position) { return; }
                                       if index and index <= view.inspectorView.readings.count
                                       {
                                           let reading = view.inspectorView.readings[index - 1]
                                           if not reading.value.isEmpty()
                                           {
                                               Clipboard.setString(reading.value)
                                           }
                                       }
                                   },
                                   list: false)

        if entries.prefix != .Line
        {
            entries.addCommand(Action.GoTo, .grid)
        }

        // `:` and an offset, in the grammar of Go to Offset, go there.
        if entries.prefix == .Line
        {
            let target = parseFileOffset(entries.query.toString(), .grid.caret, .grid.doc.fileSize, .baseAddress, .bookmarkOffset, true)
            if target != Swag.U64.Max
            {
                let value = formatDigits(target, .grid.offsetDigits)
                entries.addOptionInvocation(Action.GoTo, "position", entries.query, Viewer.jumpRowText(appStrings().lens_GoToOffset, value, entries.query), .GoTo)
            }

            return
        }

        // The commands of the context menu, so none of them needs a right click.
        let strings      = texts()
        let hasSelection = .grid.hasSelection()
        entries.add(strings.ui_SetBaseAddress, .Options, func|view = me|() { view.promptBaseAddress() }, bindId: "scope.hex.setBaseAddress")
        let canGoBack    = .navigationIndex != Swag.U64.Max and .navigationIndex > 0
        let canGoForward = .navigationIndex != Swag.U64.Max and .navigationIndex + 1 < .navigationHistory.count
        entries.add(strings.ui_Back, .ChevronLeft, func|view = me|() { discard view.navigateHistory(-1) }, disabled: not canGoBack, defaultKey: {modifiers: .Alt, key: .Left}, bindId: "scope.hex.back")
        entries.add(strings.ui_Forward, .ChevronRight, func|view = me|() { discard view.navigateHistory(1) }, disabled: not canGoForward, defaultKey: {modifiers: .Alt, key: .Right}, bindId: "scope.hex.forward")
        entries.addCommand(Action.CopyBytes, .grid)
        entries.addCommand(Action.CopyText, .grid)
        entries.addCommand(Action.CopyDump, .grid)
        entries.add(Format.toString(strings.ui_CopyOffset, offsetHex(.grid.caret)), .Copy, func|view = me|() { Clipboard.setString(offsetHex(view.grid.caret)) }, disabled: not .grid.doc.fileSize, bindId: "scope.hex.copyOffset")
        entries.add(strings.ui_CopyValue, .Copy, func|view = me|() { Clipboard.setString(view.inspectorView.headline) }, disabled: .inspectorView.headline.isEmpty(), bindId: "scope.hex.copyValue")
        for reading, index in .inspectorView.readings
        {
            let title = Format.toString(strings.ui_CopyReading, reading.label)
            entries.addOptionInvocation("scope.hex.copyReading", "position", Format.toString("%", index + 1), title, .Copy, disabled: reading.value.isEmpty())
        }

        entries.addCommand(Action.SelectAll, .grid)
        entries.add(strings.ui_SetBookmark, .GoTo, func|view = me|() { view.bookmarkOffset = view.grid.caret; view.grid.bookmarkOffset = view.bookmarkOffset; view.hasBookmark = true }, disabled: not .grid.doc.fileSize, defaultKey: {modifiers: Input.KeyModifiers.Control | .Shift, key: .B}, bindId: "scope.hex.setBookmark")
        if .hasBookmark
        {
            let bookmark = .bookmarkOffset
            let address  = offsetHex(bookmark)
            entries.add(Format.toString(strings.ui_GoToBookmark, address), .GoTo, func|view = me, bookmark|() { discard view.navigateTo(bookmark, 0) }, disabled: bookmark >= .grid.doc.fileSize, defaultKey: {modifiers: Input.KeyModifiers.Control | .Alt, key: .B}, bindId: "scope.hex.goToBookmark")
        }

        entries.add(appStrings().cmd_Options, .Options, func|view = me|() { view.showOptions() }, bindId: "scope.hex.options")

        // The zoom keys step the size of the bytes within the grid's own bounds rather than the
        // shared ones, so only actual size is the shared row.
        entries.add(appStrings().cmd_ZoomIn, .ZoomIn, func|view = me|() { view.grid.adjustFontSize(1) }, disabled: .grid.fontSize >= MaxFontSize, defaultKey: {modifiers: .Control, key: .OemPlus}, bindId: "scope.hex.zoomIn")
        entries.add(appStrings().cmd_ZoomOut, .ZoomOut, func|view = me|() { view.grid.adjustFontSize(-1) }, disabled: .grid.fontSize <= MinFontSize, defaultKey: {modifiers: .Control, key: .OemMinus}, bindId: "scope.hex.zoomOut")
        entries.addZoom(.Reset, .zoomPercent(), func|view = me|() { view.grid.resetFontSize() })
        entries.add(appStrings().cmd_ZoomMenu, .ZoomLevels, func|view = me|() { view.showZoomMenu() }, bindId: "scope.hex.zoomMenu")

        entries.add(strings.ui_CopyFormats, .Copy, func|view = me|() { view.showCopyFormatsMenu() }, disabled: not hasSelection, bindId: "scope.hex.copyFormats")
        entries.add(strings.ui_AnalysisRun, .Play, func|view = me|() { view.startAnalysis() }, disabled: .analysis.started or not .grid.doc.fileSize, bindId: "scope.hex.runAnalysis")
        if .analysisButton.isChecked or .analysisView.isLocallyVisible()
        {
            entries.add(strings.ui_AnalysisCancel, .Stop, func|view = me|() { view.analysis.cancel() }, disabled: not .analysis.started, bindId: "scope.hex.stopAnalysis")
            entries.add(strings.ui_AnalysisClose, .WndClose, func|view = me|() { view.closeAnalysis() }, bindId: "scope.hex.closeAnalysis")
            entries.add(strings.ui_AnalysisAlgorithms, .Options, func|view = me|() { view.analysisView.showAlgorithmOptions() }, bindId: "scope.hex.analysisOptions")
        }

        // Each copied checksum names its algorithm and the half-open byte range it covers.
        let result = ref .analysisView.result
        if result.hasDigests
        {
            if result.algorithms.crc32
            {
                entries.add(strings.ui_AnalysisCopyCrc32, .Copy, func|view = me|() { Clipboard.setString(view.analysisView.result.digestCopyText("CRC-32", view.analysisView.result.crc32Text())) }, bindId: "scope.hex.analysisCopyCrc32")
            }

            if result.algorithms.crc64
            {
                entries.add(strings.ui_AnalysisCopyCrc64, .Copy, func|view = me|() { Clipboard.setString(view.analysisView.result.digestCopyText("CRC-64/ECMA-182", view.analysisView.result.crc64Text())) }, bindId: "scope.hex.analysisCopyCrc64")
            }

            if result.algorithms.md5
            {
                entries.add(strings.ui_AnalysisCopyMd5, .Copy, func|view = me|() { Clipboard.setString(view.analysisView.result.digestCopyText("MD5", view.analysisView.result.md5Text())) }, bindId: "scope.hex.analysisCopyMd5")
            }

            if result.algorithms.sha1
            {
                entries.add(strings.ui_AnalysisCopySha1, .Copy, func|view = me|() { Clipboard.setString(view.analysisView.result.digestCopyText("SHA-1", view.analysisView.result.sha1Text())) }, bindId: "scope.hex.analysisCopySha1")
            }

            if result.algorithms.sha256
            {
                entries.add(strings.ui_AnalysisCopySha256, .Copy, func|view = me|() { Clipboard.setString(view.analysisView.result.digestCopyText("SHA-256", view.analysisView.result.sha256Text())) }, bindId: "scope.hex.analysisCopySha256")
            }

            if result.algorithms.sha512
            {
                entries.add(strings.ui_AnalysisCopySha512, .Copy, func|view = me|() { Clipboard.setString(view.analysisView.result.digestCopyText("SHA-512", view.analysisView.result.sha512Text())) }, bindId: "scope.hex.analysisCopySha512")
            }

            if result.algorithms.blake2s
            {
                entries.add(strings.ui_AnalysisCopyBlake2s, .Copy, func|view = me|() { Clipboard.setString(view.analysisView.result.digestCopyText("BLAKE2s-256", view.analysisView.result.blake2sText())) }, bindId: "scope.hex.analysisCopyBlake2s")
            }

            if result.algorithms.blake2b
            {
                entries.add(strings.ui_AnalysisCopyBlake2b, .Copy, func|view = me|() { Clipboard.setString(view.analysisView.result.digestCopyText("BLAKE2b-512", view.analysisView.result.blake2bText())) }, bindId: "scope.hex.analysisCopyBlake2b")
            }
        }
    }

    // Opens how the bytes are laid out and read: row width, value width, representation, byte order.
    mtd showOptions()
    {
        let sheet = OptionSheet.View.create(.optionsButton, func|view = me|(page) { view.describeOptions(page) }, owner: me)
        sheet.doModal(.optionsButton, autoDestroy: true)
    }

    mtd describeOptions(page: *OptionSheet.Page)
    {
        let strings = texts()
        page.addLink(strings.ui_RowWidth,
                     rowWidthName(.rowWidthIndex),
                     func|view = me|(rows)
                     {
                         for index in RowWidthCount
                         {
                             rows.addChoice(rowWidthName(index), index == view.rowWidthIndex, func|view, index|() { view.sendCommandEvent(ConfigureReading, [rowWidthOption(index).toString()]) })
                         }
                     },
                     icon: .theme().icon(.FitWidth, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_ValueWidth,
                     valueWidthName(.valueWidthIndex),
                     func|view = me|(widths)
                     {
                         for index in 4_u32
                         {
                             widths.addChoice(valueWidthName(index), index == view.valueWidthIndex, func|view, index|() { view.sendCommandEvent(ConfigureReading, [valueWidthOption(index).toString()]) })
                         }
                     },
                     icon: .theme().icon(.ActualSize, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_Representation,
                     formatName(.formatIndex),
                     func|view = me|(formats)
                     {
                         for index in view.formatCount()
                         {
                             formats.addChoice(formatName(index), index == view.formatIndex, func|view, index|() { view.sendCommandEvent(ConfigureReading, [numberFormatOption(index).toString()]) })
                         }
                     },
                     icon: .theme().icon(.FileCode, themeRowIconSize(.themeMetrics())))

        page.addLink(strings.ui_ByteOrder,
                     .bigEndian ? strings.ui_EndianBig : strings.ui_EndianLittle,
                     func|view = me|(orders)
                     {
                         orders.addChoice(texts().ui_EndianLittle, not view.bigEndian, func|view|() { view.sendCommandEvent(ConfigureReading, ["--bigEndian=false"]) })
                         orders.addChoice(texts().ui_EndianBig, view.bigEndian, func|view|() { view.sendCommandEvent(ConfigureReading, ["--bigEndian=true"]) })
                     },
                     icon: .theme().icon(.Sort, themeRowIconSize(.themeMetrics())))
    }

    private mtd offsetText(offset: u64)->String => formatDigits(offset, .grid.offsetDigits)

    // Returns the zoom in use, read back from the font size of the grid.
    private mtd zoomPercent()->u32
    {
        let base = .themeMetrics().defaultFixedFontSize
        return cast(u32, Math.round(cast(f32, .grid.fontSize) * 100 / cast(f32, base)))
    }

    private mtd refreshZoom() => .zoomLabel?.setText(Viewer.zoomText(.zoomPercent()))

    // Lets the user pick a zoom and applies it as the grid's font size relative to the theme's
    // fixed font size; 100% restores the default.
    private mtd showZoomMenu()
    {
        if not .zoomLabel
        {
            return
        }

        Viewer.showZoomChoices(me, .zoomLabel, .zoomPercent(), "scope.hex.setZoom")
    }

    private mtd setZoomPercent(percent: u32)
    {
        if percent == 100
        {
            .grid.resetFontSize()
        }
        else
        {
            let base = .themeMetrics().defaultFixedFontSize
            .grid.setFontSize(cast(u32, Math.max(Math.round(cast(f32, base) * cast(f32, percent) / 100), 1)))
        }
    }

    // Offers the two alternate bounded clipboard spellings beside the direct Copy Bytes action.
    private mtd showCopyFormatsMenu()
    {
        if not .grid.hasSelection()
        {
            return
        }

        with let menu = MenuCtrl.createPopup(.grid, owner: .grid)
        {
            .addItem(Action.CopyText)
            .addItem(Action.CopyDump)
        }

        discard menu.doModal(.copyFormatsButton, autoDestroy: true)
    }

    // Returns the short tag of the current value grouping, such as `x16` or `s32`.
    private mtd activeValueTag()->string
    {
        switch #complete .grid.grouping
        {
        case .Bytes:      return "u8"
        case .Hex16:      return "x16"
        case .Hex32:      return "x32"
        case .Hex64:      return "x64"
        case .Unsigned8:  return "u8"
        case .Unsigned16: return "u16"
        case .Unsigned32: return "u32"
        case .Unsigned64: return "u64"
        case .Signed8:    return "s8"
        case .Signed16:   return "s16"
        case .Signed32:   return "s32"
        case .Signed64:   return "s64"
        case .Float32:    return "f32"
        case .Float64:    return "f64"
        }
    }

    // Places the page: the grid on the reading edge with the tabs over it, and the inspector
    // floating at the right when the window leaves the grid its sixteen bytes beside it.
    mtd layoutPage()
    {
        let width = .position.width
        let wide  = width >= WideWidth
        let inset = wide ? PageInset : 0

        .tabs.left = inset + ViewInset
        .grid.scroll.margin = {inset, 0, wide ? InspectorWidth + 2 * InspectorGap : 0, 0}
        .inspector.show(wide and .grid.doc.fileSize != 0)
        if wide
        {
            let content = .inspectorView.contentHeight()
            let height  = Math.min(content, Math.max(0, .position.height - 2 * InspectorTop))
            .inspector.setPosition({width - InspectorWidth - InspectorGap, InspectorTop, InspectorWidth, height})
            .inspectorView.scroll.setScrollSize(0, content)
        }
    }

    // Selects the bytes of the structure behind tab `index`, the caret on its first byte.
    mtd selectStructure(index: u64)
    {
        let tab    = ref .structure.tabs[index]
        let offset = Format.toString("--offset=%", tab.offset)
        let length = Format.toString("--length=%", tab.length)
        .grid.sendCommandEvent(Action.GoTo, [offset.toString(), length.toString(), "--select"])
    }

    // Shows what the caret stands on: the floating inspector, the tab of its structure, and the
    // reading line under the grid.
    mtd refreshInspector()
    {
        .tabs.follow(.grid.caret)

        // The bytes under a caret that jumped far away are described when they arrive. Until then
        // the inspector keeps the last value beside the address it was read at.
        if .grid.awaitsCaret()
        {
            .refreshDetails()
            return
        }

        with let view = .inspectorView
        {
            .headline.clear()
            .caption.clear()
            .readings.clear()
            .fields.clear()
        }

        defer
        {
            .layoutPage()
            .inspectorView.invalidate()
        }

        if not .grid.doc.fileSize
        {
            .refreshDetails()
            return
        }

        let caret     = .grid.caret
        let bytes     = .grid.doc.read(caret, Math.min(16_u64, .grid.doc.fileSize - caret))
        let bigEndian = .grid.bigEndian
        if bytes.isEmpty()
        {
            .refreshDetails()
            return
        }

        .describeValue(caret, bigEndian)
        .describeReadings(bytes.toSlice(), bigEndian)
        .describeFields(caret)
        .refreshDetails()
    }

    // Writes the value under the caret in large type, and what it was read as: the field of the
    // structure that holds the caret, or the value the grid shows there.
    private mtd describeValue(caret: u64, bigEndian: bool)
    {
        let view  = .inspectorView
        let order = bigEndian ? "BE" : "LE"
        let field = .structure.fieldAt(caret)
        if field != Swag.U64.Max
        {
            let row   = ref .structure.report.rows[field]
            let bytes = .grid.doc.read(row.offset, row.length)
            if bytes.count == row.length
            {
                let declaredOrder = .structure.bigEndian ? "BE" : "LE"
                let kind = row.length == 1 ? String.from("u8") : Format.toString("u% %", row.length * 8, declaredOrder)
                view.headline = Viewer.groupThousands(readScalar(bytes.toSlice(), .structure.bigEndian))
                view.caption  = Format.toString(texts().ui_InspectorAt, kind, .offsetText(row.offset))
                return
            }
        }

        // A byte is read as a number here: the grid already shows its hexadecimal digits.
        let start    = .grid.groupStart(caret)
        let size     = .grid.valueSize()
        let kind     = size == 1 ? String.from(.activeValueTag()) : Format.toString("% %", .activeValueTag(), order)
        let bytes    = .grid.doc.read(start, size)
        let grouping = .grid.grouping == .Bytes ? Grouping.Unsigned8 : .grid.grouping
        if bytes.count == size
        {
            view.headline = Viewer.groupThousands(formatScalar(grouping, readScalar(bytes.toSlice(), bigEndian)))
        }
        else
        {
            view.headline = String.from("--")
        }

        view.caption = Format.toString(texts().ui_InspectorAt, kind, .offsetText(start))
    }

    // Reads raw scalars in the active grid order. Domain encodings use their own byte order.
    private mtd describeReadings(bytes: [..] const u8, bigEndian: bool)
    {
        let view  = .inspectorView
        let order = bigEndian ? "BE" : "LE"
        let byte  = cast(u64, bytes[0])
        view.readings.add({"u8", Viewer.groupThousands(byte), false})
        view.readings.add({"s8", formatScalar(.Signed8, byte), false})
        if bytes.count >= 2
        {
            let value = readScalar(bytes[until 2], bigEndian)
            view.readings.add({Format.toString("u16 %", order), Viewer.groupThousands(value), false})
            view.readings.add({Format.toString("s16 %", order), Viewer.groupThousands(formatScalar(.Signed16, value)), false})
            view.readings.add({Format.toString("% %", texts().ui_InspectorFloat16, order),
                               Format.toString("%{g4}", float16ToFloat(cast(u16, value))), false})
        }

        let unsignedVarint = readUleb128(bytes)
        if unsignedVarint.state != .Incomplete
        {
            var value = String.from(texts().ui_ReadingInvalid)
            if unsignedVarint.state == .Valid
            {
                value = Viewer.groupThousands(unsignedVarint.value)
            }

            view.readings.add({texts().ui_InspectorUleb128, value, false})
        }

        let signedVarint = readSleb128(bytes)
        if signedVarint.state != .Incomplete
        {
            let signedValue = cast #bit (s64, signedVarint.value)
            var value       = String.from(texts().ui_ReadingInvalid)
            if signedVarint.state == .Valid
            {
                value = Viewer.groupThousands(Format.toString("%", signedValue))
            }

            view.readings.add({texts().ui_InspectorSleb128, value, false})
        }

        if bytes.count >= 2
        {
            view.readings.add({texts().ui_InspectorBcd, readPackedBcd(bytes[until Math.min(bytes.count, 8)]), false})
        }

        if bytes.count < 4
        {
            return
        }

        view.readings.add({texts().ui_InspectorFatDateTime, readFatDateTime(bytes), false})
        let address = Format.toString("%.%.%.%",
                                      cast(u32, bytes[0]),
                                      cast(u32, bytes[1]),
                                      cast(u32, bytes[2]),
                                      cast(u32, bytes[3]))
        view.readings.add({texts().ui_InspectorIpv4, address, false})
        let rgba8 = Format.toString("#%{X02}%{X02}%{X02}%{X02}",
                                    bytes[0],
                                    bytes[1],
                                    bytes[2],
                                    bytes[3])
        view.readings.add({texts().ui_InspectorRgba8, rgba8, false})
        if bytes.count >= 16
        {
            let ipv6 = Format.toString("%{X04}:%{X04}:%{X04}:%{X04}:%{X04}:%{X04}:%{X04}:%{X04}",
                                       readScalar(bytes[until 2], true),
                                       readScalar(bytes[2 until 4], true),
                                       readScalar(bytes[4 until 6], true),
                                       readScalar(bytes[6 until 8], true),
                                       readScalar(bytes[8 until 10], true),
                                       readScalar(bytes[10 until 12], true),
                                       readScalar(bytes[12 until 14], true),
                                       readScalar(bytes[14 until 16], true))
            view.readings.add({texts().ui_InspectorIpv6, ipv6, false})

            let guid = Format.toString("%{X02}%{X02}%{X02}%{X02}-%{X02}%{X02}-%{X02}%{X02}-%{X02}%{X02}-%{X02}%{X02}%{X02}%{X02}%{X02}%{X02}",
                                       bytes[0],
                                       bytes[1],
                                       bytes[2],
                                       bytes[3],
                                       bytes[4],
                                       bytes[5],
                                       bytes[6],
                                       bytes[7],
                                       bytes[8],
                                       bytes[9],
                                       bytes[10],
                                       bytes[11],
                                       bytes[12],
                                       bytes[13],
                                       bytes[14],
                                       bytes[15])
            view.readings.add({texts().ui_InspectorGuid, guid, false})
        }

        if bytes.count >= 8
        {
            view.readings.add({texts().ui_InspectorFileTime, readFileTime(bytes), false})
        }

        let word = readScalar(bytes[until 4], bigEndian)
        view.readings.add({Format.toString("s32 %", order), Viewer.groupThousands(Format.toString("%", signedScalar(word, 4))), false})
        view.readings.add({Format.toString("u32 %", order), Viewer.groupThousands(word), false})
        view.readings.add({Format.toString("f32 %", order), Format.toString("%{g4}", cast #bit (f32, cast(u32, word))), false})

        if bytes.count >= 8
        {
            let wide = readScalar(bytes[until 8], bigEndian)
            view.readings.add({Format.toString("s64 %", order), Viewer.groupThousands(formatScalar(.Signed64, wide)), false})
            view.readings.add({Format.toString("u64 %", order), Viewer.groupThousands(wide), false})
            view.readings.add({Format.toString("f64 %", order), formatScalar(.Float64, wide), false})
        }
    }

    // Lists the fields of the structure that holds the caret, the one it stands on in strong ink.
    //
    // A structure with more fields than the card holds shows the ones around the caret.
    private mtd describeFields(caret: u64)
    {
        let group = .structure.groupAt(caret)
        if group == Swag.U64.Max
        {
            return
        }

        let rows  = .structure.fieldsOf(group)
        let field = .structure.fieldAt(caret)
        var first = 0_u64
        for row, index in rows where row == field and index >= FieldLimit
        {
            first = index + 1 - FieldLimit
        }

        for index in first until Math.min(first + FieldLimit, rows.count)
        {
            let row = ref .structure.report.rows[rows[index]]
            var line: InspectorLine
            line.label  = row.label
            line.value  = Viewer.groupThousands(row.value)
            line.strong = rows[index] == field
            if not row.detail.isEmpty()
            {
                line.value = Format.toString("% · %", line.value, row.detail)
            }

            .inspectorView.fields.add(#move line)
        }
    }

    // Writes the caret, selection, active value, and percentage to the reading line. The host adds
    // the file size and keeps the complete string as the line's tooltip.
    mtd refreshDetails()
    {
        let fileSize     = .grid.doc.fileSize
        let percent      = fileSize > 1 ? cast(f64, .grid.caret) * 100 / cast(f64, fileSize - 1) : 0_f64
        let hexCaret     = Format.toString("0x%{X}", .grid.caret)
        let decimalCaret = Format.toString("%", .grid.caret)
        var value        = .inspectorView.headline.isEmpty() or .grid.awaitsCaret() ? String.from("—") : .inspectorView.headline
        value.replace(" ", "")
        if .grid.hasSelection()
        {
            .details = Format.toString(texts().ui_DetailsSelection,
                                       percent,
                                       value,
                                       Format.toString("0x%{X}", .grid.selectionStart()),
                                       Format.toString("0x%{X}", .grid.selectionEnd()),
                                       Format.toString("%", .grid.selectionStart()),
                                       Format.toString("%", .grid.selectionEnd()),
                                       Format.toString("%", .grid.selectionLength()),
                                       Format.toString("0x%{X}", .grid.selectionLength()),
                                       hexCaret,
                                       decimalCaret)
        }
        else
        {
            .details = Format.toString(texts().ui_DetailsCaret, percent, value, hexCaret, decimalCaret)
        }

        .services.showDetails(me, .details)
    }

    mtd describeSearch(result: *Viewer.SearchPresentation)
    {
        result.placeholder    = texts().ui_SearchPlaceholder
        result.toolTip        = texts().ui_SearchHelp
        result.useTextOptions = false
    }

    // Parses `query` in the current grouping and byte order and keeps the pattern for the search,
    // reporting a visible error for an invalid value or pattern.
    mtd prepareSearch(query: string, result: *Viewer.SearchPlan)->EditBoxCheckResult
    {
        let trimmed         = Latin1.trim(query)
        let selectionScoped = Utf8.startsWith(trimmed, "selection:", .Latin1NoCase)
        let patternQuery    = selectionScoped ? Latin1.trim(cast(string, trimmed[10 to])) : query
        if selectionScoped
        {
            if Utf8.startsWith(patternQuery, "range:", .Latin1NoCase)
            {
                result.error = texts().ui_SearchRangeInvalid
                return .InvalidVisible
            }

            if not .grid.hasSelection()
            {
                result.error = texts().ui_SearchSelectionRequired
                return .InvalidVisible
            }

            if not patternQuery.count
            {
                return .Incomplete
            }

            result.byteRange = {offset: .grid.selectionStart(), length: .grid.selectionLength()}
        }

        var parsed = parseSearch(patternQuery, .grid.grouping, .grid.bigEndian)
        switch #complete parsed.state
        {
        case .Incomplete:
            return .Incomplete

        case .Invalid:
            if parsed.error == .Range
            {
                result.error = texts().ui_SearchRangeInvalid
            }
            else
            {
                result.error = parsed.error == .Value ? texts().ui_SearchValueError : texts().ui_SearchPatternError
            }

            return .InvalidVisible

        case .Valid:
            if parsed.hasByteRange
            {
                if parsed.rangeLength == 0 or not Viewer.isByteRangeInBounds(.grid.doc.fileSize, parsed.rangeOffset, parsed.rangeLength)
                {
                    result.error = texts().ui_SearchRangeInvalid
                    return .InvalidVisible
                }

                result.byteRange = {offset: parsed.rangeOffset, length: parsed.rangeLength}
            }

            .searchPattern = #move parsed.pattern
            result.span    = .searchPattern.length()
            return .Valid
        }
    }

    mtd collectSearchMatches(source: string, baseOffset: u64, result: *Array!{Viewer.SearchMatch})
    {
        .searchPattern.collectMatches(source, baseOffset, result)
    }

    // Reveals the byte range the host's search matched, and reports whether `offset` lies inside the file.
    mtd revealOffset(offset, length: u64)->bool
    {
        return .navigateTo(offset, length)
    }
}

impl Panel
{
    // Keeps the configured virtual base address available to every Go To entry point.
    mtd setBaseAddress(address: u64)
    {
        .baseAddress      = address
        .grid.baseAddress = address
    }

    // Asks for the virtual address that maps to file offset zero; entering zero clears it.
    mtd promptBaseAddress()
    {
        let current = Format.toString("0x%{X}", .baseAddress)
        with var options: EditDlgOptions
        {
            .title   = texts().ui_SetBaseAddress
            .message = texts().ui_BaseAddressMessage
            .text    = current
        }

        let dialog = EditDlg.createSingleLine(unwrap .surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        let address = parseFileOffset(dialog.text(), 0, Swag.U64.Max)
        if address != Swag.U64.Max
        {
            .setBaseAddress(address)
        }
    }

    // Builds the hex panel: command bar, analysis panel, information group and byte grid. Loads the
    // file in the background.
    func create(host: Viewer.Host)->*Panel
    {
        let services = host.services()

        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.hex")
        {
            .backgroundStyle = .View
            .services        = services
            .fileName        = host.fileName()
        }

        let metrics = result.themeMetrics()
        let actions = host.createActionGroup(3 * Viewer.ReadingCellSize + 2 * metrics.btnIcon_SpacingArrowH + 2 * metrics.action_Gap)

        with result.goToButton = Viewer.createReadingButton(actions, .GoTo)
        {
            .toolTip = texts().ui_GoTo
            .enable(false)
            .sigPressed += func|view = result|(_)
            {
                view.sendCommandEvent("scope.hex.goTo")
            }
        }

        with result.copyBytesButton = Viewer.createReadingButton(actions, .Copy)
        {
            .toolTip = texts().ui_CopyBytes
            .enable(false)
            .sigPressed += func|view = result|(_)
            {
                view.sendCommandEvent("scope.hex.copyBytes")
            }
        }

        with result.copyFormatsButton = Viewer.createReadingDropDown(actions, .Copy)
        {
            .toolTip = texts().ui_CopyFormats
            .enable(false)
            .setArrowPosition(.RightUpward)
            .sigPressed += func|view = result|(_)
            {
                view.sendCommandEvent("scope.hex.copyFormats")
            }
        }

        result.createAnalysisPanel(host)
        result.createReadingControls(host)
        result.createTabs()
        result.createGrid()
        result.createInspector()

        result.built = true
        result.layoutPage()
        result.applyLayout()
        result.grid.refreshLayout()
        result.refreshInspector()
        result.refreshZoom()
        if let memory = host.contentBytes()
        {
            result.encoded.add(memory)
            result.load.start(func|result|()->Loaded fail
            {
                var loaded: Loaded
                loaded.document.openContent(#move result.encoded)
                return loaded
            },
                              result)
        }
        else
        {
            result.load.start(host.fileName(), ref loadDocument, result)
        }

        return result
    }

    // Creates the analysis side panel, and wires the host toggle that opens it.
    private mtd createAnalysisPanel(host: Viewer.Host)
    {
        let sidePanel = host.createSidePanel(AnalysisView.PanelWidth, .theme().icon(.Information, themeActionIconSize(.themeMetrics())), texts().ui_AnalysisTip)
        with .analysisButton = sidePanel.toggle
        {
            .enable(false)
            .sigCheckedChanged += func|view = me|(button)
            {
                if view.syncingAnalysisToggle
                {
                    return
                }

                if button.isChecked
                {
                    view.sendCommandEvent("scope.hex.runAnalysis")
                }
                else
                {
                    view.sendCommandEvent("scope.hex.closeAnalysis")
                }
            }
        }

        .analysisView = AnalysisView.create(sidePanel.content, me)
    }

    // Creates the options of the layout and reading of the bytes, and the zoom, at the right of
    // the reading line.
    private mtd createReadingControls(host: Viewer.Host)
    {
        let info = host.createInfoGroup(Viewer.InfoOptionsWidth + Viewer.ZoomSlotWidth)
        with .optionsButton = Viewer.createInfoOptionsButton(info)
        {
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.hex.options") }
        }

        with .zoomLabel = Viewer.createZoomButton(info, "scope.hex.zoom", texts().ui_ZoomMenu)
        {
            .dockStyle  = .Right
            .sigPressed += func|view = me|(_) { view.sendCommandEvent("scope.hex.zoomMenu") }
        }
    }

    // Creates the strip of structure tabs over the grid; picking a tab selects its bytes.
    private mtd createTabs()
    {
        with .tabs = StructureTabs.create(me)
        {
            .position.height = TabsHeight
            .hide()
            .sigPicked += func|view = me|(_, index) { view.selectStructure(index) }
        }
    }

    // Creates the byte grid, whose caret and zoom feed the inspector, the tabs and the reading line.
    private mtd createGrid()
    {
        with .grid = GridView.create(me)
        {
            .baseAddress    = me.baseAddress
            .bookmarkOffset = me.hasBookmark ? me.bookmarkOffset : Swag.U64.Max
            .sigGoToOffset  += func|view = me|(_, offset)
            {
                view.recordNavigation(offset, view.grid.caret)
            }

            .sigCaretChanged += func|view = me|(_)
            {
                view.refreshInspector()
                view.copyBytesButton.enable(view.grid.hasSelection())
                view.copyFormatsButton.enable(view.grid.hasSelection())
            }

            .sigBytesArrived += func|view = me|(_)
            {
                view.refreshInspector()
            }

            .sigZoomChanged += func|view = me|(_)
            {
                view.refreshZoom()
            }
        }
    }

    // Creates the inspector floating at the right of the grid.
    private mtd createInspector()
    {
        with .inspector = FloatingPanel.create(me, {0, 0, InspectorWidth, 0}, "scope.hex.inspector")
        {
            .padding = {}
            .hide()
        }

        .inspectorView = InspectorView.create(.inspector)
    }
}

// Writes `offset` as a hexadecimal address a reader pastes into another tool: `0x` and eight
// digits, sixteen past four gigabytes.
func offsetHex(offset: u64)->String => offset > Swag.U32.Max ? Format.toString("0x%{X016}", offset) : Format.toString("0x%{X08}", offset)

// Creates the integrated hexadecimal view.
func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)

    host.attachView(view)
    host.setDetails(view.details)

    // The caret offset and the selection are readings of the foot of the document, not of the
    // file: the sheet keeps the file's own readings only.
    host.setInformation(func(_) {})

    with var search: Viewer.SearchApi
    {
        .revealMatch        = func|view|(match, _) => view.navigateTo(match.offset, match.length)
        .matchBounds        = func|view|(_, bounds) => view.grid.matchBounds(bounds)
        .clear              = func|view|() => view.grid.clearSearchMatch()
        .describe           = func|view|(presentation) => view.describeSearch(presentation)
        .prepare            = func|view|(query, plan) => view.prepareSearch(query, plan)
        .collectFileMatches = func|view|(source, baseOffset, matches) => view.collectSearchMatches(source, baseOffset, matches)
        .useMatches         = func|view|(matches) => view.grid.setSearchMatches(matches)
    }

    host.setSearch(search)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })

    host.setLifecycle(Viewer.loadLifecycle(view))
}
