#global internal
#global namespace Viewers.Captions

using Core, Core.Errors, Pixel, Gui, Video

// Describes the subtitle viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "subtitle"
        .staticName   = "Subtitles"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Subtitle)
        .create       = ref createViewer
        .thumbnail    = ref loadThumbnail
        .textual      = true
        .smokeFixture = "srt/sample.srt"
        .addSelectors(".srt;.vtt;.ass;.ssa;.lrc;.sub")
    }

    return result
}

// One line of a cue's words as the list sets it: a byte range of the words.
struct CueLine
{
    start: u64
    end:   u64
}

// Where one cue stands in the reading list, at the width the list was last laid out at.
struct CueRow
{
    top:      f32
    height:   f32
    visible:  bool
    wordsTop: f32
    natural:  f32 = Swag.F32.Max     // Width its widest line takes unbroken, once measured.
    lines:    Array!{CueLine}        // Empty until the row is settled.
    settled:  bool     // Whether `lines` and `height` hold for the current width.
}

// What the words of a cue take before any wrapping, judged from the advances of their characters.
struct CueEstimate
{
    paragraphs: u64     // Lines the cue itself breaks.
    widest:     f32     // Width of the widest of them.
}

// The advance each ASCII character of the words takes on its own, without kerning.
struct WordAdvances
{
    letters: [128] f32
}

impl WordAdvances
{
    mtd read(font: *Font)
    {
        for value in 0x20_u8 until 0x7F_u8
        {
            let letter = [value]
            .letters[value] = Painter.measureString(cast(string, letter[until 1]), font).width
        }
    }

    // A character outside ASCII counts as an average letter, or as a full square from the CJK
    // blocks on.
    mtd const of(lead: u8)->f32
    {
        if lead < 0x80
        {
            return .letters[lead]
        }

        return lead < 0xC0 ? 0 : lead < 0xE3 ? .letters['n'_u8] : .letters['W'_u8]
    }

    mtd const estimate(words: string)->CueEstimate
    {
        var result = CueEstimate{paragraphs: 1}
        var line: f32
        for value in words
        {
            if value == '\n'
            {
                result.paragraphs += 1
                result.widest     = Math.max(result.widest, line)
                line = 0
            }
            else
            {
                line += .of(value)
            }
        }

        result.widest = Math.max(result.widest, line)
        return result
    }

    // Judges how many lines `words` take at `width`, breaking greedily as the list does.
    mtd const countLines(words: string, width: f32)->u64
    {
        var result = 1_u64
        var line: f32     // The current line up to this character.
        var word: f32     // What of it follows the last space.
        for value in words
        {
            if value == '\n'
            {
                result += 1
                line   = 0
                word   = 0
                continue
            }

            let advance = .of(value)
            line += advance
            if value == ' '
            {
                word = 0
                continue
            }

            word += advance
            if line > width and word < line
            {
                result += 1
                line   = word
            }
        }

        return result
    }
}

// A subtitle file read on a worker, owned until the panel is destroyed.
#[Swag.NoCopy]
struct LoadedTrack
{
    #[Swag.Owns]
    track:         maybe *Subtitle.Track
    overlapGroups: Array!{CueOverlapGroup}
    duration:      f64     // When the last cue ends, in seconds.
    estimates:     Array!{CueEstimate}     // One for each cue of a track too long to be measured.
    disorder:      CueDisorder
}

impl LoadedTrack
{
    func load(fileName: string, advances: *const WordAdvances)->LoadedTrack fail
    {
        var result: #returntype
        let track = try Subtitle.Track.loadOwned(fileName, withWebVttSource: true)
        result.track         = track
        result.overlapGroups = collectCueOverlapGroups(track)
        result.duration      = track.durationInSeconds()
        result.disorder      = findCueDisorder(track)
        result.estimate(advances)
        return #move result
    }

    mtd estimate(advances: *const WordAdvances)
        where ends .estimates
    {
        let track = unwrap .track
        .estimates.clear()
        if track.cueCount() <= CueSheet.MeasuredCues
        {
            return
        }

        .estimates.reserve(track.cueCount())
        for index in track.cueCount()
        {
            .estimates.add(advances.estimate(track.cueContent(index)))
        }
    }

    mtd opDrop()
    {
        if .track
        {
            Subtitle.Track.destroy(.track)
        }
    }
}

// The search occurrence the list shows, in the words of one cue.
struct CueMatch
{
    cue:    u64 = Swag.U64.Max
    offset: u64
    length: u64
}

// Cues written out of order: each starts before the cue written just above it in the source.
struct CueDisorder
{
    count:     u64
    firstLine: u64     // Source line of the first such cue.
}

// The track orders its cues by start, so the order of the source is read back from the lines it
// retains, which only a WebVTT file has.
private func findCueDisorder(track: *const Subtitle.Track)->CueDisorder
{
    var result: CueDisorder
    var written: Array!{struct { line: u64, start: f64 }}
    for index in track.cueCount()
    {
        let line = track.cueSourceLine(index)
        if not line
        {
            return result
        }

        written.add({line, track.cueStartTime(index)})
    }

    Slice.sort(written.toSlice(), func(a, b)->s32 => a.line < b.line ? -1 : 1)
    for index in 1 until written.count
    {
        if written[index].start < written[index - 1].start
        {
            if not result.count
            {
                result.firstLine = written[index].line
            }

            result.count += 1
        }
    }

    return result
}

// A connected run of subtitle cues whose time ranges overlap.
struct CueOverlapGroup
{
    start:    f64
    end:      f64
    firstCue: u64
    endCue:   u64     // Exclusive cue index.
}

// Collects overlap groups in one pass; cues in a group are connected by strict time overlap.
private func collectCueOverlapGroups(track: *const Subtitle.Track)->Array!{CueOverlapGroup}
{
    var result: Array!{CueOverlapGroup}
    var group:  CueOverlapGroup
    var active = false
    for index in track.cueCount()
    {
        let start = track.cueStartTime(index)
        let end   = track.cueEndTime(index)
        if active and start < group.end
        {
            group.end    = Math.max(group.end, end)
            group.endCue = index + 1
            continue
        }

        if active and group.endCue - group.firstCue > 1
        {
            result.add(group)
        }

        group  = CueOverlapGroup{start, end, index, index + 1}
        active = true
    }

    if active and group.endCue - group.firstCue > 1
    {
        result.add(group)
    }

    return result
}

// Formats a cue time as HH:MM:SS,mmm, the way a subtitle file writes it.
func clockText(seconds: f64)->String
{
    let millis   = cast(u64, Math.max(Math.round(seconds * 1_000), 0.0))
    let hours    = millis / 3_600_000
    let minutes  = millis / 60_000 % 60
    let rest     = millis / 1_000 % 60
    let fraction = millis % 1_000
    return Format.toString("%{02}:%{02}:%{02},%{03}", hours, minutes, rest, fraction)
}

// Returns the established name of a subtitle syntax.
private func formatText(format: Subtitle.Format)->string
{
    switch #complete format
    {
    case .SubRip:          return "SubRip"
    case .WebVtt:          return "WebVTT"
    case .SubStationAlpha: return "ASS/SSA"
    case .Lyric:           return "LRC"
    case .MicroDvd:        return "MicroDVD"
    case .MatroskaText:    return "Matroska text"
    case .TimedText:       return "MP4 timed text"
    case .Ttml:            return "TTML"
    case .ClosedCaption:   return "Closed captions"
    case .Teletext:        return "Teletext"
    }
}

// Returns the cue count with the noun that count calls for.
private func cueCountText(count: u64)->String => count == 1 ? texts().ui_OneCue : Format.toString(texts().ui_Cues, count)
private const NormalizedExportLimit = 64 * 1024 * 1024_u64
private const RegexSourceLimit      = FileRegexSearch.SourceByteLimit
private const RegexCueBatch         = 32_u64

/*
The cues of a subtitle file as a reading list, after `scope.subtitle`.

The transcript begins with its numbered and timed cues. Words wrap inside the reading column. The current cue stands on the selection ground. The list scrolls under the
strip; only the rows in view are set. In a long track the words of the other rows are not measured
either: their height is judged from the advances of their characters, and settled as they come
into view.
*/
struct CueSheet
{
    using wnd: Wnd

    late panel: *Panel

    rows:        Array!{CueRow}
    wordEnds:    Array!{u64}     // Where the paragraph being wrapped may be measured.
    layoutWidth: f32             // Width of the view and top of the first row the rows are placed for.
    layoutTop:   f32
    wordsOrigin: Math.Point
    advances:    WordAdvances     // Read by the worker while the track loads.
    otherFont:   bool             // Whether the font changed since the advances were read.
}

impl CueSheet
{
    const ColumnWidth  = 800_f32       // Width of the reading column.
    const Gutter       = 32_f32        // Least air between the column and an edge of the window.
    const RowPadding   = 16_f32        // Air above and below the words of a row.
    const NumberX      = 16_f32        // Where the number of a cue starts, in the column.
    const TimesX       = 64_f32        // Where its time range starts.
    const WordsX       = 274_f32       // Where its words start.
    const WordsRight   = 24_f32        // Air the words keep before the end of the column.
    const WordsSize    = 15_u32        // Size of the words.
    const WordsLeading = 24_f32        // Height of one line of words.
    const TimesHeight  = 32_f32        // Height of the two lines of a time range.
    const BottomRoom   = 120_f32       // Room kept under the last row for the rhythm and the readings.
    const MeasuredCues = 1_000_u64     // The longest track whose every row is measured at once.

    mtd wordsFont()->*Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches => .theme().createDefaultFont(WordsSize)
    mtd monoFont()->*Font
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches  => .theme().createDefaultFontFs(.themeMetrics().defaultFixedFontSize)

    mtd voiceText(index: u64)->String
    {
        var result: #returntype
        let track = unwrap .panel.track
        for voiceIndex in track.cueVoiceCount(index)
        {
            if voiceIndex
            {
                result += " · "
            }

            result += track.cueVoice(index, voiceIndex)
        }

        return result
    }

    mtd column()->Math.Rectangle
    {
        let room  = .clientRect()
        let width = Math.min(ColumnWidth, Math.max(0, room.width - 2 * Gutter))
        return Math.Rectangle{Math.round((room.width - width) * 0.5), 0, width, room.height}
    }

    // Splits the words of cue `index` into the lines they take at `width`, breaking between words
    // and at the line breaks the cue carries. A cue known to fit is not measured again: the whole
    // track is laid out at every width the window takes.
    mtd wrapCue(index: u64, width: f32, row: *CueRow)
        where ends .wordEnds
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
        where ends row.lines
    {
        let words = .panel.track!.cueContent(index)
        let fits  = row.natural <= width
        var widest: f32
        var start:  u64
        row.lines.clear()
        for
        {
            let stop = Math.min(Utf8.indexOf(words, "\n", start), words.count)
            if fits
            {
                row.lines.add(CueLine{start, stop})
            }
            else
            {
                widest = Math.max(widest, .wrapParagraph(words, start, stop, width, ref row.lines))
            }

            if stop == words.count
            {
                break
            }

            start = stop + 1
        }

        if not fits
        {
            row.natural = widest
        }
    }

    // Adds the lines that `words[start until stop]` takes at `width`. Returns the width of the
    // whole paragraph on one line, or `F32.Max` when it is too long to have been measured whole.
    private mtd wrapParagraph(words: string, start, stop: u64, width: f32, lines: *Array!{CueLine})->f32
    {
        // A line only grows wider as it takes characters, so the first word that overflows it is
        // bisected. No line of the column holds more words than the first probe takes.
        const FirstProbe = 64_u64

        // A line is measured at the end of each word and after each space.
        .wordEnds.clear()
        for at in start until stop where words[at] == ' ' or at + 1 == stop or words[at + 1] == ' '
        {
            .wordEnds.add(at + 1)
        }

        let font    = .wordsFont()
        let count   = .wordEnds.count
        var natural = start == stop ? 0.0_f32 : Swag.F32.Max
        var line    = start
        var first   = 0_u64
        while first < count
        {
            var fitting  = first     // The ends before this one fit.
            var overflow = count     // This one and those after it do not.
            while fitting < overflow
            {
                let probe = overflow == count ? Math.min(fitting + FirstProbe, count) - 1 :
                            fitting + (overflow - fitting) / 2
                let measured = Painter.measureString(words[line until .wordEnds[probe]], font).width
                if line == start and .wordEnds[probe] == stop
                {
                    natural = measured
                }

                if measured > width
                {
                    overflow = probe
                }
                else
                {
                    fitting = probe + 1
                }
            }

            if overflow == count
            {
                break
            }

            // The line ends at the last space it reached. A word wider than the column is not cut.
            let end   = .wordEnds[overflow]
            var space = end - 1
            while space > line and words[space] != ' '
            {
                space -= 1
            }

            if words[space] != ' '
            {
                if end == stop
                {
                    break
                }

                space = end
            }

            lines.add(CueLine{line, space})
            line = space + 1
            while first < count and .wordEnds[first] <= line
            {
                first += 1
            }
        }

        lines.add(CueLine{line, stop})
        return natural
    }

    // Returns the width the words of the list have at the current width of the view.
    private mtd wordsWidth()->f32 => Math.max(1, .column().width - .wordsOrigin.x - WordsRight)

    // Gives row `index` the lines its words take, and moves the rows after it when it was judged wrong.
    mtd settle(index: u64)
    {
        let row = ref .rows[index]
        if row.settled or not row.visible
        {
            return
        }

        .wrapCue(index, .wordsWidth(), row)
        row.settled = true
        let height = rowHeight(row, row.lines.count)
        let moved  = height - row.height
        if moved == 0
        {
            return
        }

        row.height = height
        for after in index + 1 until .rows.count
        {
            .rows[after].top += moved
        }

        let last = ref .rows[.rows.count - 1]
        .panel.scroll.setScrollSize(0, last.top + last.height + BottomRoom)
    }

    private func rowHeight(row: *const CueRow, lines: u64)->f32 =>
        Math.max(TimesHeight, row.wordsTop + cast(f32, lines) * WordsLeading) + 2 * RowPadding

    private mtd firstRowTop()->f32 => .panel.stripInset() + .themeMetrics().floating_Inset

    // Reports whether every row is placed for the view as it stands. Its height places none.
    mtd isLaidOut()->bool
    {
        return .panel != null and
               .rows.count == .panel.track!.cueCount() and
               .layoutWidth == .clientRect().width and
               .layoutTop == .firstRowTop()
    }

    // Places every row at the width of the view, and tells the scroll window how tall the list is.
    mtd relayout()
    {
        // The scroll window lays its view out as soon as it makes it, before the list is joined to its panel.
        if .panel == null
        {
            return
        }

        // Before the page has a width every word would take a line of its own; the first real width
        // lays the cues out.
        let column = .column()
        if column.width <= 0
        {
            .rows.clear()
            return
        }

        let timestamp = Format.toString("→ %", clockText(.panel.duration))
        let timeRight = TimesX + Painter.measureString(timestamp, .monoFont()).width + RowPadding
        .wordsOrigin = column.width < timeRight + 136 ?
                       Math.Point{NumberX, TimesHeight + RowPadding} :
                       Math.Point{Math.max(timeRight, Math.min(column.width * 0.34, WordsX)), 0}
        let words = .wordsWidth()
        .layoutWidth = .clientRect().width
        .layoutTop   = .firstRowTop()
        var y     = .layoutTop
        let track = unwrap .panel.track
        .rows.resize(track.cueCount())
        let measured = .rows.count <= MeasuredCues
        if not measured and .otherFont
        {
            .otherFont = false
            .advances.read(.wordsFont())
            .panel.loaded.estimate(ref .advances)
        }

        for ref row, index in .rows
        {
            row.top     = y
            row.settled = false
            row.visible = .panel.matchesDuration(index)
            if not row.visible
            {
                row.height = 0
                row.lines.clear()
                continue
            }

            row.wordsTop = .wordsOrigin.y + (track.cueVoiceCount(index) != 0 ? WordsLeading : 0)
            if measured
            {
                .wrapCue(index, words, row)
                row.settled = true
                row.height  = rowHeight(row, row.lines.count)
            }
            else
            {
                let estimate = ref .panel.loaded.estimates[index]
                row.lines.clear()
                row.height = rowHeight(row,
                                       estimate.widest <= words ? estimate.paragraphs :
                                       .advances.countLines(track.cueContent(index), words))
            }

            y += row.height
        }

        .panel.scroll.setScrollSize(0, y + BottomRoom)
        .invalidate()
    }

    // Returns the band of row `index` in the coordinates of the list, across the column.
    mtd rowRect(index: u64)->Math.Rectangle
    {
        let column = .column()
        let row    = ref .rows[index]
        return Math.Rectangle{column.x, row.top, column.width, row.height}
    }

    // Returns the cue whose row holds the point `pt` of the list, or `Swag.U64.Max`.
    mtd cueAt(pt: Math.Point)->u64
    {
        for ref row, index in .rows where pt.y >= row.top and pt.y < row.top + row.height
        {
            if row.visible
            {
                return index
            }
        }

        return Swag.U64.Max
    }

    // Scrolls the least that brings row `index` into view, clear of the strip.
    mtd reveal(index: u64)
    {
        if index >= .rows.count or not .rows[index].visible
        {
            return
        }

        // The rows that will stand above it in the view settle first, so that none moves it later.
        var above = .clientRect().height
        var first = index
        .settle(index)
        while first and above > 0
        {
            first -= 1
            .settle(first)
            above -= .rows[first].height
        }

        let row    = ref .rows[index]
        let top    = .scrollPos.y + .panel.stripInset()
        let bottom = .scrollPos.y + .clientRect().height - BottomRoom
        if row.top < top
        {
            .panel.scroll.setScrollPos(0, row.top - .panel.stripInset())
        }
        else if row.top + row.height > bottom
        {
            .panel.scroll.setScrollPos(0, row.top + row.height - .clientRect().height + BottomRoom)
        }
    }

    // Returns where the match is set, in the coordinates of the list.
    mtd matchRect(match: CueMatch)->Math.Rectangle
    {
        var result: #returntype
        if match.cue >= .rows.count or not .rows[match.cue].visible
        {
            return result
        }

        .settle(match.cue)
        let font   = .wordsFont()
        let column = .column()
        let words  = .panel.track!.cueContent(match.cue)
        let row    = ref .rows[match.cue]
        for line, index in row.lines where match.offset >= line.start and match.offset <= line.end
        {
            let x     = column.x + .wordsOrigin.x + Painter.measureString(words[line.start until match.offset], font).width
            let end   = Math.min(match.offset + match.length, line.end)
            let width = Painter.measureString(words[match.offset until end], font).width
            let top   = row.top + RowPadding + row.wordsTop + cast(f32, index) * WordsLeading
            return Math.Rectangle{x, top, width, WordsLeading}
        }

        return result
    }

    // Writes row `index`: the selection ground of the current cue, its number, its time range and
    // its words.
    mtd paintRow(painter: *Painter, index: u64)
    {
        let colors   = .themeColors()
        let metrics  = .themeMetrics()
        let mono     = .monoFont()
        let words    = .wordsFont()
        let band     = .rowRect(index)
        let current  = index == .panel.currentCue
        let selected = .panel.isCueSelected(index)
        if selected
        {
            painter.setParams(.Antialiased)
            painter.fillRoundRect(band, metrics.corner_Control, metrics.corner_Control, colors.selection)
        }

        if current
        {
            painter.fillRect(Math.Rectangle{band.x, band.y, 3, band.height}, colors.caret)
        }

        let top = band.y + RowPadding
        painter.drawString(band.x + NumberX, top, Format.toString("%", index + 1), mono, colors.faintText)

        let track = unwrap .panel.track
        painter.drawString(band.x + TimesX, top, clockText(track.cueStartTime(index)), mono, current ? colors.text : colors.softText)
        let ending = Format.toString("→ %", clockText(track.cueEndTime(index)))
        painter.drawString(band.x + TimesX, top + TimesHeight * 0.5, ending, mono, colors.faintText)

        let row       = ref .rows[index]
        let x         = band.x + .wordsOrigin.x
        let fontInset = (WordsLeading - words.height) * 0.5
        if row.wordsTop > .wordsOrigin.y
        {
            let width = Math.max(1, band.width - .wordsOrigin.x - WordsRight)
            let voice = Painter.elideString(.voiceText(index).toString(), words, width, .deviceScale())
            painter.drawString(x, top + .wordsOrigin.y + fontInset, voice, words, colors.softText)
        }

        let text = track.cueContent(index)
        for line, lineIndex in row.lines
        {
            let y = top + row.wordsTop + cast(f32, lineIndex) * WordsLeading + fontInset
            painter.drawString(x, y, text[line.start until line.end], words, colors.text)
        }
    }
}

impl IWnd for CueSheet
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        if not .isLaidOut()
        {
            .relayout()
        }

        let painter = evt.paintContext.painter

        // The list is set in document coordinates; only the rows in view are written. The rows
        // follow one another down the list, so a binary search finds the first one that reaches
        // the view, and the writing stops at the first one below it.
        var band = .clientRect()
        band.offset(.scrollPos)
        var first = 0_u64
        var last  = .rows.count
        while first < last
        {
            let middle = first + (last - first) / 2
            let row    = ref .rows[middle]
            if row.top + row.height < band.y
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        for index in first until .rows.count
        {
            if .rows[index].top > band.bottom()
            {
                break
            }

            if .rows[index].visible
            {
                .settle(index)
                .paintRow(painter, index)
            }
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        // Telling the scroll window how tall the list is resizes the list itself.
        if not .isLaidOut()
        {
            .relayout()
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .ThemeChanged
        {
            .otherFont = true
        }

        if evt.kind == .ThemeChanged and .rows.count
        {
            // The font may have changed with it.
            .rows.clear()
            .relayout()
        }

        evt.accepted = false
    }

    // A click makes its cue current; Shift extends the selected contiguous range.
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind != .Pressed or evt.button != .Left
        {
            evt.accepted = false
            return
        }

        .setFocus()
        let cue = .cueAt(.surfaceToLocal(evt.surfacePos) + .scrollPos)
        if cue != Swag.U64.Max
        {
            .panel.setCurrentCue(cue, extend: evt.modifiers.has(.Shift))
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        let panel = .panel
        switch
        {
        case evt.modifiers == .Control and (evt.key == .PageUp or evt.key == .Up):     panel.sendCommandEvent("scope.subtitle.previousCue")
        case evt.modifiers == .Control and (evt.key == .PageDown or evt.key == .Down): panel.sendCommandEvent("scope.subtitle.nextCue")
        case evt.modifiers == .Control and evt.key == .Home:                           panel.sendCommandEvent("scope.subtitle.firstCue")
        case evt.modifiers == .Control and evt.key == .End:                            panel.sendCommandEvent("scope.subtitle.lastCue")
        case evt.modifiers == .Control and evt.key == .C:                              panel.sendCommandEvent("scope.subtitle.copyCue")
        case evt.modifiers == (.Control | .Shift) and evt.key == .C:                   panel.sendCommandEvent("scope.subtitle.copySelectedCues")
        case evt.modifiers == .Shift and evt.key == .Up:                               panel.sendCommand!{CueNavigationOptions}("scope.subtitle.previousCue", {extend: true})
        case evt.modifiers == .Shift and evt.key == .Down:                             panel.sendCommand!{CueNavigationOptions}("scope.subtitle.nextCue", {extend: true})
        case evt.modifiers == .None and evt.key == .Up:                                panel.sendCommandEvent("scope.subtitle.previousCue")
        case evt.modifiers == .None and evt.key == .Down:                              panel.sendCommandEvent("scope.subtitle.nextCue")
        case evt.modifiers == .None and evt.key == .Home:                              panel.sendCommandEvent("scope.subtitle.firstCue")
        case evt.modifiers == .None and evt.key == .End:                               panel.sendCommandEvent("scope.subtitle.lastCue")
        default: evt.accepted = false
        }
    }
}

/*
The rhythm of the track under the list: each cue a short rule as long as it lasts, the current
one marked with the caret.

It shows the cues of the minute around the current cue, so the reader sees where the dialogue
thickens and where it rests.
*/
private struct CueNavigationOptions
{
    #[CommandLine.ArgParams(help: "Grow the selection instead of moving it.")]
    extend: bool
}

struct CueRhythm
{
    using wnd: Wnd

    late panel: *Panel
}

impl CueRhythm
{
    const Height    = 56_f32       // Height of the strip the rhythm stands in.
    const Span      = 60_f64       // Seconds the strip shows at once.
    const Lead      = 0.35_f64     // Share of them that comes before the current cue.
    const RuleSize  = 4_f32        // Thickness of the rule of a cue.
    const RuleGap   = 4_f32        // Least air between two rules.
    const MarkWidth = 2_f32        // Width of the mark of the current cue.
    const MarkSize  = 16_f32       // Height of that mark.

    // The left edge of the minute shown, shared by drawing and click-to-time navigation.
    mtd timeWindowStart()->f64
    {
        let track = unwrap .panel.track
        let focus = .panel.currentCue == Swag.U64.Max ? 0 : .panel.currentCue
        return Math.max(track.cueStartTime(0), track.cueStartTime(focus) - Span * Lead)
    }

    // Maps a local point on the ruler to its subtitle time, clamped to the visible minute.
    mtd timeAt(point: Math.Point)->f64
    {
        let room     = .clientRect()
        let width    = Math.min(CueSheet.ColumnWidth, Math.max(0, room.width - 2 * CueSheet.Gutter)) - 2 * CueSheet.NumberX
        let left     = Math.round((room.width - width) * 0.5)
        let fraction = Math.clamp((point.x - left) / Math.max(width, 1), 0, 1)
        return .timeWindowStart() + cast(f64, fraction) * Span
    }
}

impl IWnd for CueRhythm
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let panel = .panel
        let track = unwrap panel.track
        if not track.cueCount()
        {
            return
        }

        let painter = evt.paintContext.painter
        let colors  = .themeColors()
        let room    = .clientRect()
        let width   = Math.min(CueSheet.ColumnWidth, Math.max(0, room.width - 2 * CueSheet.Gutter)) - 2 * CueSheet.NumberX
        let left    = Math.round((room.width - width) * 0.5)
        let centerY = room.vertCenter()

        // The minute shown leads to the current cue and goes on past it, from the first cue at most.
        let start = .timeWindowStart()
        let scale = cast(f64, width) / Span

        // The track orders its cues by their start, so the first one that starts past the minute
        // ends the rules. One that started earlier may still last into it, so those are all read.
        painter.setParams(.Antialiased)
        for index in track.cueCount()
        {
            let first = track.cueStartTime(index)
            let last  = track.cueEndTime(index)
            if first > start + Span
            {
                break
            }

            if last < start
            {
                continue
            }

            let x0 = left + cast(f32, (Math.max(first, start) - start) * scale)
            let x1 = left + cast(f32, (Math.min(last, start + Span) - start) * scale) - RuleGap
            if x1 <= x0
            {
                continue
            }

            painter.fillRoundRect(Math.Rectangle{x0, centerY - RuleSize * 0.5, x1 - x0, RuleSize}, RuleSize * 0.5, RuleSize * 0.5, colors.strongLine)
        }

        // Accent strips group cue intervals that overlap, including connected chains of overlaps.
        for ref group in panel.loaded.overlapGroups
        {
            if group.end <= start or group.start >= start + Span
            {
                continue
            }

            let x0 = left + cast(f32, (Math.max(group.start, start) - start) * scale)
            let x1 = left + cast(f32, (Math.min(group.end, start + Span) - start) * scale)
            painter.fillRoundRect(Math.Rectangle{x0, centerY - RuleSize * 1.5, Math.max(2, x1 - x0), RuleSize * 0.5},
                                  RuleSize * 0.25,
                                  RuleSize * 0.25,
                                  colors.arc)
        }

        if panel.currentCue != Swag.U64.Max
        {
            let x = left + cast(f32, (track.cueStartTime(panel.currentCue) - start) * scale)
            painter.fillRect(Math.Rectangle{Math.round(x), centerY - MarkSize * 0.5, MarkWidth, MarkSize}, colors.caret)
        }
    }

    // Clicking the ruler selects the cue at that time; a quiet gap follows Go to Time's rule.
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind != .Pressed or evt.button != .Left or .panel.track == null
        {
            evt.accepted = false
            return
        }

        .panel.revealTime(.timeAt(.surfaceToLocal(evt.surfacePos)))
    }
}

// Carries one bounded regular expression across the cue batches of a query.
private struct CueRegexSearch
{
    matcher:        ViewerRegexSearch
    pending:        Array!{Viewer.SearchMatch}
    remainingBytes: u64
    sourceLimited:  bool
    capped:         bool
}

// Presents a timed subtitle file as a reading list of its cues.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late
    {
        scroll:     *ScrollWnd
        sheet:      *CueSheet
        rhythm:     *CueRhythm
        timeButton: *IconButton
    }

    load:               Viewer.BackgroundLoad!{LoadedTrack}
    loaded:             LoadedTrack
    emptyTrack:         Subtitle.Track            // Stands for the file until its worker has read it.
    track:              maybe *Subtitle.Track     // Borrowed from `loaded` or `emptyTrack`.
    fileName:           String
    services:           Viewer.HostServices
    currentCue:         u64 = Swag.U64.Max
    selectionAnchor:    u64 = Swag.U64.Max
    duration:           f64
    minimumCueDuration: f64
    match:              CueMatch
    regex:              CueRegexSearch
}

impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.subtitle.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        let failure = .load.finishDiagnostic(ref .loaded)
        if failure.kind != .None
        {
            .services.failed(me, ref failure)
            return
        }

        .track    = .loaded.track
        .duration = .loaded.duration
        .sheet.relayout()
        .rhythm.invalidate()
        .refreshReadings()
        .services.loadingChanged(me)
        .services.informationChanged(me)
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .regex = {}
        .track = null
    }
}

impl Panel
{
    mtd retire()->bool => .load.retire()

    // The transcript starts with its cues. The reading line identifies the selection, format and active filter.
    mtd identity()->String
    {
        var result = Format.toString("% · %", .cuePosition(), formatText(.track!.sourceFormat()))
        if .minimumCueDuration > 0
        {
            result += Format.toString(" · %", Format.toString(texts().ui_FilterMarker, .minimumCueDuration))
        }

        return result
    }

    mtd matchesDuration(index: u64)->bool
    {
        if index >= .track!.cueCount()
        {
            return false
        }

        return .minimumCueDuration <= 0 or .track.cueEndTime(index) - .track.cueStartTime(index) >= .minimumCueDuration
    }

    // Returns what the readings say on the left: the current cue among all, or how many there are.
    mtd cuePosition()->String
    {
        if .currentCue == Swag.U64.Max
        {
            return cueCountText(.track!.cueCount())
        }

        return Format.toString(texts().ui_CuePosition, .currentCue + 1, .track!.cueCount())
    }

    // Teaches the keys that select and copy cues in the tooltip of the sheet.
    private mtd teachSelection()
    {
        let words = texts()
        .sheet.setToolTip(words.ui_SelectCuesHint)
        .sheet.addToolTipHint("Shift", words.hint_ShiftClick)
        .sheet.addToolTipHint("Shift ↑, Shift ↓", words.hint_ExtendRange)
        .sheet.addToolTipHint(Input.formatKeyShortcut(.CtrlShift, .C), words.hint_CopyRange)
    }

    mtd retranslate()
        where ends any CueSheet.toolTipHints
    {
        .timeButton.toolTip = texts().ui_GoToTime
        .rhythm.toolTip     = texts().ui_OverlapMarkerHint
        .teachSelection()
        .refreshReadings()
        .sheet.invalidate()
    }

    // Says the current cue on the readings at the foot: its rank on the left, its time on the right,
    // spelled as every clock of Swag Scope spells one.
    mtd refreshReadings()
    {
        if .load.isPending()
        {
            return
        }

        .services.showDetails(me, .identity())
        let time = .currentCue == Swag.U64.Max ? Viewer.durationText(.duration) : Viewer.timeText(.track!.cueStartTime(.currentCue))
        .timeButton.setQuietText(time)
        .services.chromeChanged(me)
    }

    // Makes cue `index` the current one, brings its row into view, and says it at the foot.
    mtd isCueSelected(index: u64)->bool
    {
        if index >= .track!.cueCount() or not .matchesDuration(index)
        {
            return false
        }

        let anchor = .selectionAnchor == Swag.U64.Max ? .currentCue : .selectionAnchor
        return .currentCue != Swag.U64.Max and
               index >= Math.min(anchor, .currentCue) and
               index <= Math.max(anchor, .currentCue)
    }

    mtd selectedCueCount()->u64
    {
        if .currentCue == Swag.U64.Max
        {
            return 0
        }

        var count = 0_u64
        let first = Math.min(.selectionAnchor == Swag.U64.Max ? .currentCue : .selectionAnchor, .currentCue)
        let last  = Math.max(.selectionAnchor == Swag.U64.Max ? .currentCue : .selectionAnchor, .currentCue)
        for index in first until last + 1 where .matchesDuration(index)
        {
            count += 1
        }

        return count
    }

    mtd setCurrentCue(index: u64, extend = false)
    {
        if index >= .track!.cueCount()
        {
            return
        }

        let oldAnchor = .selectionAnchor
        if not extend or .selectionAnchor == Swag.U64.Max
        {
            .selectionAnchor = index
        }

        if .currentCue == index and oldAnchor == .selectionAnchor
        {
            return
        }

        .currentCue = index
        .sheet.reveal(index)
        .refreshReadings()
        .sheet.invalidate()
        .rhythm.invalidate()
    }

    mtd setMinimumCueDuration(seconds: f64)
    {
        if not Math.isFinite(seconds)
        {
            return
        }

        .minimumCueDuration = Math.max(seconds, 0.0)
        if .currentCue < .track!.cueCount() and not .matchesDuration(.currentCue)
        {
            .currentCue      = Swag.U64.Max
            .selectionAnchor = Swag.U64.Max
        }

        .sheet.relayout()
        .scroll.setScrollPos(0, 0)
        .refreshReadings()
        .rhythm.invalidate()
    }

    mtd copyCurrentCue()
    {
        if .currentCue != Swag.U64.Max
        {
            Clipboard.setString(.track!.cueContent(.currentCue))
        }
    }

    // Takes an owned, plain transcript of every decoded cue for the shared print layout.
    mtd const printTranscript()->String fail
    {
        let track = unwrap .track
        const MaxTranscriptBytes = 1024 * 1024_u64
        var html: String
        for index in track.cueCount()
        {
            let words = track.cueContent(index)
            if words.count > MaxTranscriptBytes - html.count
            {
                fail OverflowError{}
            }

            let timing = Format.toString(texts().ui_CueDetailsHeader, index + 1, clockText(track.cueStartTime(index)), clockText(track.cueEndTime(index)))
            html += #raw "<p style='white-space:pre-wrap'><strong>"
            Package.appendHtmlEscaped(ref html, timing)
            html += "</strong><br>"
            Package.appendHtmlEscaped(ref html, words)
            html += "</p>"
            if html.count > MaxTranscriptBytes
            {
                fail OverflowError{}
            }
        }

        return #move html
    }

    mtd cueDetails(index: u64)->String
    {
        let track = unwrap .track
        if index >= track.cueCount()
        {
            return {}
        }

        let strings    = texts()
        let start      = track.cueStartTime(index)
        let end        = track.cueEndTime(index)
        let content    = track.cueContent(index)
        let identifier = track.cueIdentifier(index)
        let settings   = track.cueTimingSettings(index)
        var result     = Format.toString(strings.ui_CueDetailsHeader, index + 1, clockText(start), clockText(end))
        let duration   = end - start
        if duration > 0 and Math.isFinite(duration)
        {
            // Count Unicode code points in the transcript. Its line breaks and other controls
            // do not contribute to the reading speed. Spaces and punctuation do.
            var count  = 0_u64
            var offset = 0_u64
            while offset < content.count
            {
                let {c, eat} = Utf8.decodeRune(content[offset to])
                offset += eat
                if not Unicode.isControl(c)
                {
                    count += 1
                }
            }

            result += "\n\n"
            result += Format.toString(strings.ui_CueReadingSpeed, cast(f64, count) / duration)
            result += "\n"
            result += Format.toString(strings.ui_CueReadingCount, count, duration)
        }

        if identifier.count
        {
            result += "\n\n"
            result += Format.toString("%\n%", strings.ui_CueIdentifier, identifier)
        }

        if settings.count
        {
            result += "\n\n"
            result += Format.toString("%\n%", strings.ui_CueSettings, settings)
        }

        result += "\n\n"
        result += content
        return result
    }

    mtd inspectCurrentCue()
    {
        if .track and .currentCue < .track.cueCount() and .surface
        {
            MessageDlg.ok(.surface, .cueDetails(.currentCue), {title: texts().ui_InspectCue})
        }
    }

    mtd inspectCurrentCueSource()
    {
        if not .surface or not .track
        {
            return
        }

        let line = .track.cueSourceLine(.currentCue)
        if not line
        {
            return
        }

        let strings = texts()
        let source  = String.from(.track.cueSourceBlock(.currentCue))
        let message = Format.toString("%\n\n%", Format.toString(strings.ui_CueSourceLine, line), source)
        let dialog  = MessageDlg.create(.surface, message, {title: strings.ui_InspectCueSource})
        dialog.addButton(strings.ui_CopyCueSource, Dialog.BtnOk, true)
        dialog.addButton(Gui.strings().dlg_Close, Dialog.BtnCancel)
        if dialog.doModal() == Dialog.BtnOk
        {
            Clipboard.setString(source)
        }
    }

    // Copies every visible cue in the selected range with original cue numbers and times.
    mtd selectedCuesText()->String
    {
        var result: String
        if .currentCue == Swag.U64.Max
        {
            return result
        }

        let anchor = .selectionAnchor == Swag.U64.Max ? .currentCue : .selectionAnchor
        let first  = Math.min(anchor, .currentCue)
        let last   = Math.max(anchor, .currentCue)
        for index in first until last + 1 where .matchesDuration(index)
        {
            if not result.isEmpty()
            {
                result += "\n"
            }

            result += Format.toString("%\n% --> %\n%", index + 1, clockText(.track!.cueStartTime(index)), clockText(.track.cueEndTime(index)), .track.cueContent(index))
        }

        return result
    }

    mtd copySelectedCues()
    {
        if .selectedCueCount() > 1
        {
            Clipboard.setString(.selectedCuesText())
        }
    }

    mtd copySelectionOrCurrentCue()
    {
        if .selectedCueCount() > 1
        {
            .copySelectedCues()
        }
        else
        {
            .copyCurrentCue()
        }
    }

    // Serializes the decoded track to deterministic SubRip; refuses output above the export bound.
    mtd normalizedTranscript()->String fail
    {
        var result: String
        for index in .track!.cueCount()
        {
            let block = Format.toString("%\n% --> %\n%\n\n", index + 1, clockText(.track.cueStartTime(index)), clockText(.track.cueEndTime(index)), .track.cueContent(index))
            if block.count > NormalizedExportLimit - Math.min(result.count, NormalizedExportLimit)
            {
                fail Errors.UnsupportedFormatError{texts().ui_ExportTooLarge}
            }

            result += block
        }

        return result
    }

    mtd normalizationLossSummary()->String
    {
        return Format.toString(texts().ui_NormalizationLoss,
                               formatText(.track!.sourceFormat()),
                               .track.cueCount(),
                               .track.discardedCueCount())
    }

    private mtd confirmNormalization()->bool
    {
        if not .surface
        {
            return false
        }

        var options: MessageDlgOptions
        options.title = texts().ui_NormalizationTitle
        return MessageDlg.confirm(.surface, .normalizationLossSummary(), texts().ui_NormalizationQuestion, options: options) == Dialog.BtnYes
    }

    mtd copyNormalizedTranscript()
    {
        if not .confirmNormalization()
        {
            return
        }

        var text: String
        catch { text = try .normalizedTranscript() } as e
        {
            .services.failed(me, Viewer.failureText(e))
            return
        }

        Clipboard.setString(text)
    }

    mtd exportNormalizedTranscriptTo(path: string) fail
    {
        let text = try .normalizedTranscript()
        try File.writeAllTextAtomic(path, text)
    }

    mtd promptExportNormalizedTranscript()
    {
        if not .surface
        {
            return
        }

        if not .confirmNormalization()
        {
            return
        }

        let initialFolder = Path.directoryName(me.fileName) orelse ""
        let initialName   = Format.toString("%.normalized.srt", Path.fileNameWithoutExtension(me.fileName) orelse "subtitles")
        with var options: FileDlgOptions
        {
            .mode          = .CreateFile
            .title         = texts().ui_ExportNormalized
            .initialFolder = initialFolder
            .initialName   = initialName
            .filters.add({texts().ui_NormalizationFile, ".srt"})
        }

        let dialog = FileDlg.create(.surface, options)
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        catch .exportNormalizedTranscriptTo(dialog.selectedPath()) as e
        {
            .services.failed(me, Viewer.failureText(e))
        }
    }

    // Returns the words of every cue in order, without their times, a blank line between two cues.
    mtd dialogueText()->String
    {
        var result: String
        for index in .track!.cueCount()
        {
            if index
            {
                result += "\n\n"
            }

            result += .track.cueContent(index)
        }

        return result
    }

    // Shows the first cue still on screen at `seconds`, or the last cue when the track has ended.
    // A cue's end is exclusive: at that very instant, or in the gap after it, the next cue is the
    // one to come.
    mtd revealTime(seconds: f64)
    {
        let count = .track!.cueCount()
        if not count
        {
            return
        }

        var lastMatch = Swag.U64.Max
        for index in count where .matchesDuration(index)
        {
            lastMatch = index
            if .track.cueEndTime(index) > seconds
            {
                discard .revealCue(index)
                return
            }
        }

        if lastMatch != Swag.U64.Max
        {
            discard .revealCue(lastMatch)
        }
    }

    // Adds the matches of the cues from `progress` on, for as long as a frame allows. Returns whether
    // the last cue was reached.
    mtd collectMatches(text: string, options: Viewer.SearchOptions, progress: *u64, result: *Array!{Viewer.SearchMatch})->bool
        where ends result
    {
        const CueBatch     = 512_u64
        const Microseconds = 8_000_u64
        var matcher = catch Viewer.createNameMatcher(text, options) { return true }
        let count   = .track!.cueCount()
        let start   = Time.monotonicMicroseconds()
        while deref progress < count and Time.monotonicMicroseconds() - start < Microseconds
        {
            let end = Math.min(count, deref progress + CueBatch)
            for index in deref progress until end
            {
                Viewer.collectTextMatches(.track.cueContent(index), ref matcher, index, 0, 0, result)
            }

            deref progress = end
        }

        return deref progress == count
    }

    // The track already owns decoded cue text. Search a bounded batch per host callback and
    // keep its matches private until the complete query can publish them.
    private mtd collectRegexMatches(query: string, options: Viewer.SearchOptions, progress: *u64, matches: *Array!{Viewer.SearchMatch})->bool
    {
        if not deref progress
        {
            .regex = {}
            .regex.remainingBytes = RegexSourceLimit
            .regex.matcher.prepare(query, options)
        }

        let count = .track!.cueCount()
        let end   = Math.min(count, deref progress + RegexCueBatch)
        while deref progress < end and .regex.matcher.status == .Complete
        {
            if Swag.isCancelled()
            {
                .regex.matcher.status = .Cancelled
                break
            }

            if not .collectRegexCue(deref progress)
            {
                break
            }

            deref progress += 1
        }

        if deref progress == end and end < count
        {
            return false
        }

        if .regex.matcher.status == .Complete and not .regex.sourceLimited
        {
            deref matches = #move .regex.pending
        }

        .regex.matcher.expression.clear()
        .regex.pending = {}
        return true
    }

    private mtd collectRegexCue(index: u64)->bool
    {
        let text = .track!.cueContent(index)
        if text.count > .regex.remainingBytes
        {
            .regex.sourceLimited = true
            return false
        }

        .regex.remainingBytes -= text.count
        var offset: u64
        while offset < text.count
        {
            let found = .regex.matcher.nextMatch(text, offset)
            if not found.found
            {
                break
            }

            if .regex.pending.count == ViewerWindow.SearchMatchLimit
            {
                .regex.capped = true
                return false
            }

            let span = found.span
            .regex.pending.add({major: index, offset: span.start, length: span.end - span.start})
            offset = span.end
        }

        return .regex.matcher.status == .Complete
    }

    private mtd regexReport()->Viewer.RegexSearchReport
    {
        var result: #returntype
        let status = .regex.matcher.status
        result.invalidPattern = status == .InvalidPattern
        result.cancelled      = status == .Cancelled
        result.capped         = .regex.capped
        if not result.cancelled
        {
            result.error = .regex.sourceLimited ? Format.toString(texts().ui_SearchSourceLimit, displaySize(RegexSourceLimit)) :
                           viewerRegexSearchError(status) orelse ""
        }

        return result
    }

    mtd revealMatch(match: Viewer.SearchMatch, _: string)->bool
    {
        if match.major >= .track!.cueCount()
        {
            return false
        }

        if not .matchesDuration(match.major)
        {
            .setMinimumCueDuration(0)
        }

        .match = CueMatch{match.major, match.offset, match.length}
        .setCurrentCue(match.major)
        .sheet.reveal(match.major)
        .sheet.invalidate()
        return true
    }

    // Reports where the revealed match is written, in surface coordinates.
    mtd searchBounds(result: *Math.Rectangle)->bool
    {
        var rect = .sheet.matchRect(.match)
        if rect.isEmpty()
        {
            return false
        }

        rect.offset(-.sheet.scrollPos.x, -.sheet.scrollPos.y)
        let origin = .sheet.localToSurface(Math.Point{})
        rect.offset(origin.x, origin.y)
        deref result = rect
        return true
    }

    mtd clearSearch()
    {
        .regex = {}
        .match = {}
        .sheet.invalidate()
    }

    mtd revealCue(index: u64, extend = false)->bool
    {
        if index >= .track!.cueCount()
        {
            return false
        }

        if not .matchesDuration(index)
        {
            .setMinimumCueDuration(0)
        }

        .setCurrentCue(index, extend)
        .sheet.setFocus()
        return true
    }

    // Moves to an adjacent cue. With no current cue, begin at the first cue in either direction.
    mtd navigateCueCommand(forward: bool, arguments: [..] const string)
    {
        var options: CueNavigationOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        discard .navigateCue(forward, extend: options.extend)
    }

    mtd navigateCue(forward: bool, extend = false)->bool
    {
        let count = .track!.cueCount()
        if not count
        {
            return false
        }

        if .currentCue == Swag.U64.Max
        {
            if forward
            {
                for index in count where .matchesDuration(index)
                {
                    return .revealCue(index, extend)
                }
            }
            else
            {
                for index in reversed(count) where .matchesDuration(index)
                {
                    return .revealCue(index, extend)
                }
            }

            return false
        }

        if forward
        {
            for index in .currentCue + 1 until count where .matchesDuration(index)
            {
                return .revealCue(index, extend)
            }
        }
        else
        {
            for index in reversed(.currentCue) where .matchesDuration(index)
            {
                return .revealCue(index, extend)
            }
        }

        return false
    }

    mtd navigateCueBoundary(last: bool)->bool
    {
        let count = .track!.cueCount()
        if not count
        {
            return false
        }

        if last
        {
            for index in reversed(count) where .matchesDuration(index)
            {
                return .revealCue(index)
            }
        }
        else
        {
            for index in count where .matchesDuration(index)
            {
                return .revealCue(index)
            }
        }

        return false
    }

    // Gives the lens the ways through the cues and the time of the track.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
        where entries.positionInvoke keeps me
    {
        let strings = texts()
        let count   = .track!.cueCount()

        entries.addPositionCommand("scope.subtitle.goToTime",
                                   strings.ui_GoToTime,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       if not position.count
                                       {
                                           view.promptGoToTime()
                                           return
                                       }

                                       let current = view.currentCue < view.track!.cueCount() ? view.track.cueStartTime(view.currentCue) : 0
                                       let target  = Viewer.parseTimeAddress(position, current, view.duration)
                                       if target >= 0
                                       {
                                           view.revealTime(target)
                                       }
                                   },
                                   disabled: not count)

        entries.addPositionCommand("scope.subtitle.goToCue",
                                   strings.ui_GoToCue,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       if not position.count
                                       {
                                           view.promptGoToCue()
                                           return
                                       }

                                       let number = catch StrConv.toU64(position)
                                       {
                                           return
                                       }
                                       if number
                                       {
                                           discard view.revealCue(number - 1)
                                       }
                                   },
                                   disabled: not count)

        // `:` and an instant goes to the cue on screen then; a whole number is also a cue.
        if entries.prefix == .Line
        {
            let query  = entries.query.toString()
            let now    = .currentCue < count ? .track.cueStartTime(.currentCue) : 0
            let target = count ? Viewer.parseTimeAddress(query, now, .duration) : -1
            if target >= 0
            {
                entries.addOptionInvocation("scope.subtitle.goToTime", "position", entries.query, Viewer.timeJumpText(target, entries.query), .GoTo)
            }

            let cue = catch StrConv.toU64(Latin1.trim(query))
            {
                return
            }
            if cue < 1 or cue > count
            {
                return
            }

            let entry = entries.addOptionInvocation("scope.subtitle.goToCue", "position", Latin1.trim(query), Format.toString(strings.ui_GoToCueNumber, cue), .GoTo)
            if entry
            {
                entry.lead = Format.toString("%", cue)
            }

            return
        }

        entries.add(strings.ui_CopyCue, .Copy, func|view = me|() { view.copySelectionOrCurrentCue() }, disabled: .currentCue >= count, defaultKey: {modifiers: .Control, key: .C}, bindId: "scope.subtitle.copyCue")
        entries.add(strings.ui_InspectCue, .Information, func|view = me|() { view.inspectCurrentCue() }, disabled: .currentCue >= count, bindId: "scope.subtitle.inspectCue")
        if .track and .track.format == .WebVtt
        {
            entries.add(strings.ui_InspectCueSource, .Information, func|view = me|() { view.inspectCurrentCueSource() }, disabled: .track.cueSourceLine(.currentCue) == 0, bindId: "scope.subtitle.inspectCueSource")
        }

        entries.add(strings.ui_CopyDialogue, .Copy, func|view = me|() { Clipboard.setString(view.dialogueText()) }, disabled: not count, bindId: "scope.subtitle.copyDialogue")
        entries.add(strings.ui_CopySelectedCues, .Copy, func|view = me|() { view.copySelectedCues() }, disabled: .selectedCueCount() < 2, defaultKey: {modifiers: .Control | .Shift, key: .C}, bindId: "scope.subtitle.copySelectedCues")
        entries.add(strings.ui_CopyNormalized, .Copy, func|view = me|() { view.copyNormalizedTranscript() }, disabled: not count, bindId: "scope.subtitle.copyNormalized")
        entries.add(strings.ui_ExportNormalized, .SaveAs, func|view = me|() { view.promptExportNormalizedTranscript() }, disabled: not count, bindId: "scope.subtitle.exportNormalized")

        entries.add(.minimumCueDuration > 0 ? strings.ui_ClearDurationFilter : strings.ui_FilterDuration, .Filter, func|view = me|() { view.promptFilterDuration() }, bindId: "scope.subtitle.filterDuration")
        entries.addArgumentCommand("scope.subtitle.previousCue",
                                   strings.ui_PreviousCue,
                                   .ChevronLeft,
                                   func|view = me|(args) { view.navigateCueCommand(false, args) },
                                   defaultKey: {modifiers: .Control, key: .PageUp},
                                   argumentHelp: "Use extend: true to grow the selection to the previous cue instead of moving it.",
                                   argumentType: CueNavigationOptions)
        entries.addArgumentCommand("scope.subtitle.nextCue", strings.ui_NextCue, .ChevronRight, func|view = me|(args) { view.navigateCueCommand(true, args) }, defaultKey: {modifiers: .Control, key: .PageDown}, argumentHelp: "Use extend: true to grow the selection to the next cue instead of moving it.", argumentType: CueNavigationOptions)
        entries.add(strings.ui_FirstCue, .ChevronUp, func|view = me|() { discard view.navigateCueBoundary(false) }, defaultKey: {modifiers: .Control, key: .Home}, bindId: "scope.subtitle.firstCue")
        entries.add(strings.ui_LastCue, .ChevronDown, func|view = me|() { discard view.navigateCueBoundary(true) }, defaultKey: {modifiers: .Control, key: .End}, bindId: "scope.subtitle.lastCue")
    }

    mtd promptGoToCue()
        where ends any Surface
    {
        let count = .track!.cueCount()
        if not count
        {
            return
        }

        let message = Format.toString(texts().ui_CueRange, count)
        let dialog  = EditDlg.createSingleLine(unwrap .surface, {title: texts().ui_GoToCue, message: message, text: "1"})
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        var parseErrorOutcome: Swag.Error
        var cue: #decltype(expect StrConv.toU64(dialog.text()))
        catch { cue = try StrConv.toU64(dialog.text()) } into parseErrorOutcome
        let parseError = parseErrorOutcome.value()
        if parseError == null and cue and cue <= count
        {
            discard .revealCue(cue - 1)
        }
    }

    // Asks for a time and reveals the first cue that has not ended by then, or the last cue.
    //
    // The time is read as the lens reads one, but from the start of the track and without an end:
    // an instant past the last cue shows the last cue. Like the Go to Time of a film, the box
    // offers where the reader stands as the clocks spell it: the start of the current cue, or zero
    // before any cue is current, since the track reads zero as the start of a cue it lacks.
    mtd promptGoToTime()
        where ends any Surface
    {
        let count = .track!.cueCount()
        if not count
        {
            return
        }

        let current = Viewer.timeText(.track.cueStartTime(.currentCue))
        let dialog  = EditDlg.createSingleLine(unwrap .surface, {title: texts().ui_GoToTime, message: texts().ui_TimeRange, text: current})
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        let seconds = Viewer.parseTimeAddress(dialog.text(), 0, Swag.F64.Max)
        if seconds >= 0
        {
            .revealTime(seconds)
        }
    }

    // Filters the transcript to cues at least this long; zero restores the full list.
    mtd promptFilterDuration()
        where ends any Surface
    {
        let current = Format.toString("%{f2}", .minimumCueDuration)
        let dialog  = EditDlg.createSingleLine(unwrap .surface,
                                               {title: texts().ui_FilterDuration, message: texts().ui_FilterDurationHint, text: current})
        if dialog.doModal() != Dialog.BtnOk
        {
            return
        }

        let seconds = catch StrConv.toF64(Latin1.trim(dialog.text()))
        {
            return
        }
        if not Math.isFinite(seconds) or seconds < 0
        {
            return
        }

        .setMinimumCueDuration(seconds)
    }

    // Builds the reading list, the rhythm under it, and the time at the foot that asks for a time
    // to reach. The file is read on a worker.
    func create(host: Viewer.Host)->*Panel
    {
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.subtitle")
        {
            .backgroundStyle = .View
            .track           = ref .emptyTrack
            .fileName        = host.fileName()
            .services        = host.services()
        }

        with result.rhythm = Wnd.create!{CueRhythm}(result, {0, 0, 0, CueRhythm.Height})
        {
            .panel           = result
            .dockStyle       = .Bottom
            .backgroundStyle = .Transparent
            .toolTip         = texts().ui_OverlapMarkerHint
        }

        with result.scroll = Wnd.create!{ScrollWnd}(result, "scope.subtitle.scroll", {})
        {
            .dockStyle = .Center
            .updateFlags(.TransparentBars | .DisableHorizontal)
        }

        with result.sheet = result.scroll.createView!{CueSheet}()
        {
            .panel           = result
            .backgroundStyle = .Transparent
            .focusPolicy     = .Tab
            .wndFlags        |= WndFlags.NoFocusRing
        }

        result.teachSelection()

        let info = host.createInfoGroup(160)
        with result.timeButton = IconButton.createQuiet(info, "scope.subtitle.time", menu: false)
        {
            .dockStyle = .Right
            .toolTip   = texts().ui_GoToTime
            .style.setFont(result.theme().createDefaultFontFs(12), .Regular)
            .sigPressed += func|view = result|(_) { view.sendCommandEvent("scope.subtitle.goToTime") }
        }

        result.applyLayout()
        result.sheet.advances.read(result.sheet.wordsFont())
        result.load.start(func|view = result|()->LoadedTrack fail => try LoadedTrack.load(view.fileName, ref view.sheet.advances), result)
        return result
    }
}

// Creates the integrated timed-subtitle document view and connects it to the host.
impl Panel
{
    // Describes the subtitles in the information sheet: how many cues, over how long.
    mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        let track = .track
        if not track
        {
            return
        }

        var data: MediaInfoData
        data.addFigure(.Custom, cueCountText(track.cueCount()))
        if track.discardedCueCount()
        {
            data.addText(texts().ui_SkippedCueRecords, Format.toString("%", track.discardedCueCount()))
        }

        if .duration > 0
        {
            data.addFigure(.Duration, Viewer.durationText(.duration))
        }

        // Timing a subtitler checks: cues that start before the one before them has ended, and
        // the shortest time a cue stays on screen. The track orders its cues by their start.
        let count = track.cueCount()
        if count
        {
            var overlaps = 0_u64
            var shortest = Swag.F64.Max
            var lastEnd  = Swag.F64.NegInf
            for index in count
            {
                let start = track.cueStartTime(index)
                let end   = track.cueEndTime(index)
                if start < lastEnd
                {
                    overlaps += 1
                }

                lastEnd  = Math.max(lastEnd, end)
                shortest = Math.min(shortest, end - start)
            }

            data.add(.Timing, group: true)
            data.add(.Overlaps, Format.toString("%", overlaps))
            data.add(.ShortestCue, Format.toString("%{f2} s", shortest))
            let disorder = ref .loaded.disorder
            if disorder.count
            {
                data.addText(texts().ui_OutOfOrderCues, Format.toString(texts().ui_OutOfOrderCuesValue, disorder.count, disorder.firstLine))
            }
        }

        data.describe(sheet)
    }
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })

    with var search: Viewer.SearchApi
    {
        .revealMatch       = func|view|(match, text)->bool => view.revealMatch(match, text)
        .matchBounds       = func|view|(_, bounds)->bool => view.searchBounds(bounds)
        .clear             = func|view|() { view.clearSearch() }
        .reportRegexSearch = func|view|()->Viewer.RegexSearchReport => view.regexReport()
    }

    search.collectMatches = func|view|(query, options, progress, matches)->bool
    {
        if view.load.isPending()
        {
            return false
        }

        if options.regularExpression
        {
            return view.collectRegexMatches(query, options, progress, matches)
        }

        return view.collectMatches(query, options, progress, matches)
    }

    host.setSearch(search)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setLifecycle(Viewer.loadLifecycle(view))
}
