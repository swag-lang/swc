#global internal
#global namespace Viewers.Epub

using Core, Gui, Audio, Video

// Offers the book's declared chapter order before the generic archive structure.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "epub"
        .staticName   = "EPUB"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Epub)
        .create       = ref createViewer
        .smokeFixture = "epub/sample.epub"
        .thumbnail    = ref loadThumbnail
        .addSelectors(".epub")
    }

    return result
}

// Prefer the declared cover, then render the first reading document.
func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let source = catch loadThumbnailSource(fileName) { return {} }
    if source.bytes.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    var image: Image
    if source.coverPath.isEmpty()
    {
        let bytes    = source.bytes.toSlice()
        let encoding = Text.detectEncoding(bytes[until Math.min(bytes.count, 4096)])
        let bom      = Text.hasBom(bytes, encoding) ? Text.bomLength(encoding) : 0
        if not Text.looksLikeText(bytes, encoding)
        {
            return {}
        }

        let html = Text.decode(bytes[bom to], encoding)
        return try renderRichDocumentThumbnail(html, maxSide, colors: colors)
    }
    else if Path.lowercaseExtension(source.coverPath) == ".svg"
    {
        let drawing = catch Svg.Drawing.parse(cast(string, source.bytes.toSlice())) { return {} }
        if Swag.isCancelled()
        {
            return {}
        }

        let largest = Math.max(drawing.width, drawing.height, 1)
        let scale   = Math.min(cast(f32, maxSide) / largest, 1)
        return drawing.rasterize(cast(s32, Math.max(Math.round(drawing.width * scale), 1)),
                                 cast(s32, Math.max(Math.round(drawing.height * scale), 1)),
                                 2)
    }
    else
    {
        image = catch Image.decode(source.coverPath, source.bytes.toSlice()) { return {} }
    }

    if Swag.isCancelled()
    {
        return {}
    }

    let largest = Math.max(image.width, image.height)
    if largest > maxSide
    {
        let scale = cast(f32, maxSide) / cast(f32, largest)
        image.resize(Math.max(1, cast(s32, cast(f32, image.width) * scale)),
                     Math.max(1, cast(s32, cast(f32, image.height) * scale)),
                     .Bilinear)
    }

    return image
}

enum ReadingColumn { Compact, Comfortable, Wide }

struct ReadingVisit
{
    chapter:  u64
    position: HtmlReadingPosition
    fragment: String
    resource: String
    paged:    bool
}

private const SearchChapterLimit = 32 * 1024 * 1024_u64

private struct SearchQuery
{
    text:        string
    chapterOnly: bool
}

// Search the book by default. Scope prefixes stay stable across languages; translated help shows
// `chapter:`/`book:` or their French aliases.
private func parseSearchQuery(query: string)->SearchQuery
{
    let typed = Latin1.trim(query)
    let colon = Utf8.indexOf(typed, ':'_rune)
    if colon == Swag.U64.Max
    {
        return {text: query}
    }

    let scopeName = Latin1.trim(typed[until colon])
    let scoped    = Latin1.trim(typed[colon + 1 to])
    if Utf8.compare(scopeName, "chapter", .Latin1NoCase) == 0 or Utf8.compare(scopeName, "chapitre", .Latin1NoCase) == 0
    {
        return {text: scoped, chapterOnly: true}
    }

    if Utf8.compare(scopeName, "book", .Latin1NoCase) == 0 or Utf8.compare(scopeName, "livre", .Latin1NoCase) == 0
    {
        return {text: scoped}
    }

    return {text: query}
}

impl Panel
{
    // Describes the book in the information sheet: its chapters, then what its package says of it.
    internal mtd describeInformation(sheet: *InfoSheet)
    {
        if not .book.chapters.count
        {
            return
        }

        var data: MediaInfoData
        let count = .book.chapters.count
        data.addFigure(.Sections, count == 1 ? String.from(texts().ui_OneChapter) : Format.toString(texts().ui_Chapters, count))
        let metadata = ref .book.metadata
        data.add(.Document, group: true)
        if not metadata.title.isEmpty()
        {
            data.add(.Title, metadata.title)
        }

        if not metadata.creators.isEmpty()
        {
            data.add(.Author, metadata.creators)
        }

        let language = knownLanguage(metadata.language)
        if not language.isEmpty()
        {
            data.add(.Language, language)
        }

        if not metadata.publisher.isEmpty()
        {
            data.add(.Publisher, metadata.publisher)
        }

        if not metadata.date.isEmpty()
        {
            data.add(.Published, metadata.date)
        }

        data.describe(sheet)
    }
}

// Owns book navigation while the HTML control streams the selected chapter and its resources.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    book:                  Book
    load:                  Viewer.BackgroundLoad!{Book}
    loadProgress:          u64     // One atomic publication pairs the phase and its percentage.
    failure:               Viewer.FailureDiagnostic
    services:              Viewer.HostServices
    fileName:              String
    fileIdentity:          String
    chapter:               u64 = Swag.U64.Max
    resource:              String
    currentPath:           String
    view:                  maybe *HtmlView
    contents:              Array!{NavigationEntry}
    zoomPercent:           u32 = 100
    readingColumn:         ReadingColumn = .Comfortable
    paged:                 bool
    paginationUnavailable: bool
    history:               Viewer.History!{ReadingVisit}
    bookmark:              ReadingVisit
    hasBookmark:           bool
    pendingPosition:       HtmlReadingPosition
    fragment:              String
    resumeChapter:         u64 = Swag.U64.Max
    resumeOffset:          u64 = Swag.U64.Max
    resumeIdentity:        String
    resumePositionVersion: u32
    resumeTextOffset:      u64 = Swag.U64.Max
    resumeLineFraction:    f32
    resumeAtStart:         bool
    resumePositionPending: bool
    canvasColor:           Color
    searchSkipped:         bool
    regexSearch:           RegexWorker
    readingTimer:          maybe *Timer

    overlayReader:         Video.Reader
    overlaySoundFile:      SoundFile
    overlaySound:          maybe *const SoundFile
    overlayVoice:          maybe *Voice
    overlayAudioPath:      String
    overlayLoad:           Viewer.BackgroundLoad!{bool}
    overlayPendingCue:     u64 = Swag.U64.Max
    overlayToast:          maybe *Toast
    overlayCueIndex:       u64 = Swag.U64.Max
    overlayClipEnd:        f64
    overlayPlaying:        bool
    overlayEngineAcquired: bool
    overlayTimer:          maybe *Timer

    using steps: Viewer.PageSteps
    edges:       Viewer.PageEdges

    late
    {
        outline:         *DocumentOutline
        status:          *Label
        chapterLabel:    *IconButton
        zoomLabel:       *IconButton
        readAloudButton: *IconButton
    }
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.epub.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onStateEvent(evt: *StateEvent)
    {
        if evt.kind == .Hide and (.overlayPlaying or .overlayPendingCue != Swag.U64.Max)
        {
            .pauseOverlay()
        }
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .readingTimer
        {
            .stopTimer(ref .readingTimer)
            .followReading(markOutline: false)
        }
        else if evt.timer == .overlayTimer
        {
            .advanceOverlay()
        }
        else
        {
            evt.accepted = false
        }
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .overlayLoad.claim(evt)
        {
            .finishOverlayLoad()
            return
        }

        if evt.task == ref .regexSearch.task
        {
            .regexSearch.task.waitSubmission(evt.submission)
            if evt.submission == .regexSearch.task.currentSubmission()
            {
                .regexSearch.discardCancelled()
            }

            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        .failure = .load.finishDiagnostic(ref .book)
        if .failure.kind != .None
        {
            .services.failed(me, ref .failure)
            return
        }

        if .book.chapters.isEmpty()
        {
            .services.loadingChanged(me)
            return
        }

        .publishContents()
        .edges.mirrored = .book.pageProgressionDirection == .RightToLeft
        let resumeMatches = .resumeChapter < .book.chapters.count and
                            .resumeIdentity == .fileIdentity and
                            .fileIdentity == viewerFileIdentity(.fileName)
        let chapter = resumeMatches ? .resumeChapter : 0
        if not resumeMatches
        {
            .rejectResumePosition()
        }

        .showChapter(chapter)
        .services.loadingChanged(me)
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if .handleHistoryKey(evt)
        {
            return
        }

        let direction = Viewer.pageKeyDirection(evt)
        if direction
        {
            .steps.turn(direction)
            return
        }

        evt.accepted = false
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .refreshNavigation()
            .followReading(markOutline: false)
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}

private impl Panel
{
    internal mtd publishLoadingProgress(progress: Viewer.LoadingProgress)
    {
        Atomic.set(ref .loadProgress, Math.make64(cast(u32, progress.phase), cast #bit(u32, progress.percent)))
    }

    mtd readLoadingProgress()->Viewer.LoadingProgress
    {
        let snapshot = Atomic.get(ref .loadProgress)
        let percent  = cast #bit(s32, cast(u32, snapshot & 0xFFFF_FFFF_u64))
        switch cast(u32, snapshot >> 32)
        {
        case cast(u32, Viewer.LoadingPhase.IndexingDocument):    return {phase: .IndexingDocument, percent}
        case cast(u32, Viewer.LoadingPhase.ExtractingResources): return {phase: .ExtractingResources, percent}
        default: return {}
        }
    }

    internal mtd prepareResume(chapter, sourceOffset: u64, identity: string, paged: bool, positionVersion: u32, textOffset: u64, lineFraction: f32, atStart: bool)
    {
        .resumeChapter         = chapter
        .resumeOffset          = sourceOffset
        .resumeIdentity        = identity
        .paged                 = paged
        .resumePositionVersion = positionVersion
        .resumeTextOffset      = textOffset
        .resumeLineFraction    = lineFraction
        .resumeAtStart         = atStart
        .resumePositionPending = false

        // The archive can finish before the host applies the saved chapter.
        if not .load.isPending() and .fileIdentity == identity and chapter < .book.chapters.count
        {
            if chapter != .chapter or not .resource.isEmpty() or not .view
            {
                .showChapter(chapter)
            }
            else if .resumePositionVersion == 1
            {
                .resumePositionPending = true
                .restoreResumePosition()
            }
            else
            {
                if .resumeOffset != Swag.U64.Max
                {
                    discard .view.revealFileOffset(.resumeOffset, "")
                }

                .finishResumePosition()
            }
        }
    }

    mtd finishResumePosition()
    {
        .resumePositionPending = false
        .resumeChapter         = Swag.U64.Max
        .resumeOffset          = Swag.U64.Max
        .resumeIdentity.clear()
        .resumePositionVersion = 0
        .resumeTextOffset      = Swag.U64.Max
        .resumeLineFraction    = 0
        .resumeAtStart         = false
    }

    mtd rejectResumePosition()
    {
        .paged = false
        .finishResumePosition()
    }

    internal mtd restoreResumePosition()
    {
        if not .resumePositionPending or not .view or .chapter != .resumeChapter or .resource.count > 0
        {
            return
        }

        if .resumeIdentity != .fileIdentity or .fileIdentity != viewerFileIdentity(.fileName)
        {
            .rejectResumePosition()
            return
        }

        if .view.restoreReadingPosition(.resumeOffset,
                                        .resumeTextOffset,
                                        .resumeLineFraction,
                                        .resumeAtStart)
        {
            .finishResumePosition()
            .followReading()
            return
        }

        if .view.isLoading()
        {
            return
        }

        if .resumeOffset != Swag.U64.Max
        {
            discard .view.revealFileOffset(.resumeOffset, "")
        }

        .finishResumePosition()
    }

    mtd hasMediaOverlay()->bool => .chapter < .book.chapters.count and not .book.chapters[.chapter].mediaOverlay.cues.isEmpty()

    mtd refreshOverlayControl()
    {
        if .readAloudButton == null
        {
            return
        }

        let active = .overlayPlaying or .overlayPendingCue != Swag.U64.Max
        let icon   = active ? ThemeIcons.Pause : ThemeIcons.Play
        .readAloudButton.setIcon(.theme().icon(icon, themeActionIconSize(.themeMetrics())))
        .readAloudButton.setChecked(active)
        .readAloudButton.toolTip = active ? texts().ui_PauseReading : texts().ui_ReadAloudTip
        .readAloudButton.enable(.hasMediaOverlay())
    }

    mtd toggleOverlay()
    {
        if .overlayPlaying or .overlayPendingCue != Swag.U64.Max
        {
            .pauseOverlay()
        }
        else if .overlayCueIndex == Swag.U64.Max
        {
            .playOverlayCue(0)
        }
        else
        {
            if not .overlayVoice
            {
                .playOverlayCue(.overlayCueIndex)
                return
            }

            catch .overlayVoice.play() as e
            {
                .services.failed(me, Viewer.failureText(e))
                return
            }

            .overlayPlaying = true
            .refreshOverlayControl()
        }
    }

    mtd playOverlayCue(index: u64)
    {
        if not .hasMediaOverlay() or index >= .book.chapters[.chapter].mediaOverlay.cues.count
        {
            .stopOverlay()
            return
        }

        let cue = ref .book.chapters[.chapter].mediaOverlay.cues[index]
        if .overlayLoad.isPending() or .book.needsAudio(cue.audioPath)
        {
            .overlayCueIndex   = index
            .overlayPendingCue = index
            .overlayPlaying    = false
            .destroyOverlayVoice()
            if not .overlayLoad.isPending()
            {
                .overlayLoad.fileName = cue.audioPath
                .overlayLoad.start(func|view = me|()->bool fail
                {
                    try view.book.materializeAudio(view.fileName, view.overlayLoad.fileName)
                    return true
                },
                                   me)
            }

            .refreshOverlayControl()
            return
        }

        if not .overlayEngineAcquired
        {
            if not Sound.acquireEngine()
            {
                .services.failed(me, texts().err_AudioEngine)
                return
            }

            .overlayEngineAcquired = true
        }

        let path = .book.audioFile(cue.audioPath)
        if .overlayAudioPath != cue.audioPath or not .overlayVoice
        {
            .destroyOverlayVoice()
            .overlayReader.close()
            .overlaySoundFile = {}
            .overlaySound     = null
            if Path.lowercaseExtension(cue.audioPath) == ".mp4"
            {
                catch { .overlayReader = try Video.Reader.open(path) } as e
                {
                    .services.failed(me, Viewer.failureText(e))
                    .stopOverlay()
                    return
                }

                .overlaySound = .overlayReader.audioTrack(0)
            }
            else
            {
                catch { .overlaySoundFile = try SoundFile.load(path, false) } as e
                {
                    .services.failed(me, Viewer.failureText(e))
                    .stopOverlay()
                    return
                }

                .overlaySound = ref .overlaySoundFile
            }

            if not .overlaySound
            {
                .services.failed(me, texts().err_UnsupportedAudio)
                .stopOverlay()
                return
            }

            .overlayAudioPath = cue.audioPath
            .overlayVoice     = catch Voice.create(.overlaySound) as e
            {
                .services.failed(me, Viewer.failureText(e))
                .stopOverlay()
                return
            }
        }

        let sound = unwrap .overlaySound
        let begin = Math.max(cue.clipBegin - sound.timelineStartSeconds(), 0)
        let frame = cast(u64, begin * cast(f64, sound.sampleRateHz()))
        catch .overlayVoice.seekSampleFrame(frame) as e
        {
            .services.failed(me, Viewer.failureText(e))
            .stopOverlay()
            return
        }

        catch .overlayVoice.play() as e
        {
            .services.failed(me, Viewer.failureText(e))
            .stopOverlay()
            return
        }

        .overlayCueIndex = index
        .overlayClipEnd  = cue.clipEnd
        .overlayPlaying  = true
        if .view and .view.navigateToFragment(Format.toString("#%", cue.fragment.toString()))
        {
            .fragment = cue.fragment
            .followReading()
        }

        .refreshOverlayControl()
    }

    mtd finishOverlayLoad()
    {
        let cancelled = .overlayLoad.task.isCancelled()
        var ready: bool
        let failure   = .overlayLoad.finishDiagnostic(ref ready)
        let pending   = .overlayPendingCue
        .overlayPendingCue = Swag.U64.Max
        if pending == Swag.U64.Max
        {
            return
        }

        if not cancelled and failure.kind != .None
        {
            .stopOverlay()
            if not .overlayToast
            {
                .overlayToast = Toast.create(me)
            }

            .overlayToast.show(texts().ui_NarrationUnavailable, failure.text(), .Failure)
            return
        }

        // A new playback request can arrive while a cancelled request is retiring.
        .playOverlayCue(pending)
    }

    mtd cancelOverlayLoad()
    {
        .overlayPendingCue = Swag.U64.Max
        if .overlayLoad.isPending()
        {
            .overlayLoad.task.cancel()
        }
    }

    mtd pauseOverlay()
    {
        .cancelOverlayLoad()
        if .overlayVoice
        {
            catch .overlayVoice.pause()
        }

        .overlayPlaying = false
        .refreshOverlayControl()
    }

    mtd stopOverlay()
    {
        .cancelOverlayLoad()
        .destroyOverlayVoice()
        .overlayCueIndex = Swag.U64.Max
        .overlayClipEnd  = 0
        .overlayPlaying  = false
        .refreshOverlayControl()
    }

    mtd advanceOverlay()
    {
        if not .overlayPlaying or not .overlayVoice
        {
            return
        }

        if not .overlaySound
        {
            .stopOverlay()
            return
        }

        let sound    = .overlaySound
        let position = sound.timelineStartSeconds() + .overlayVoice.playbackPositionSeconds()
        if position >= .overlayClipEnd or not .overlayVoice.isPlaying()
        {
            .playOverlayCue(.overlayCueIndex + 1)
        }
    }

    mtd destroyOverlayVoice()
    {
        if .overlayVoice
        {
            catch .overlayVoice.stop()
            .overlayVoice.destroy()
            .overlayVoice = null
        }
    }

    mtd publishContents()
    {
        .contents.clear()
        for chapter in .book.chapters.count
        {
            // A chapter-start landmark precedes the TOC entries that lead into the chapter.
            for entry in .book.navigation.landmarks where entry.chapter == chapter
            {
                .contents.add(entry)
            }

            for entry in .book.navigation.entries where entry.chapter == chapter
            {
                .contents.add(entry)
            }
        }

        // Printed-page labels are a separate section after the reading-order outline.
        for entry in .book.navigation.pages where entry.chapter != Swag.U64.Max
        {
            .contents.add(entry)
        }

        if .contents.isEmpty()
        {
            for chapter, index in .book.chapters
            {
                var entry: NavigationEntry
                entry.title   = chapter.id
                entry.path    = chapter.path
                entry.chapter = index
                .contents.add(#move entry)
            }
        }

        var headings: Array!{DocumentHeading}
        for entry, index in .contents
        {
            let title = entry.landmark ? Format.toString("%: %", texts().ui_Landmark, entry.title) :
                        (entry.pageLabel ? Format.toString(texts().ui_PrintPage, entry.title) : entry.title)
            headings.add(DocumentHeading{title, entry.landmark ? 1 : entry.level, index})
        }

        .outline.publish(headings.toSlice())
        .outline.failure = .book.navigation.failure
        .outline.refresh()
    }

    mtd refreshNavigation()
    {
        let paged = .isPaged()
        .steps.unit             = paged ? .Page : .Chapter
        .previousButton.toolTip = paged ? appStrings().ui_PreviousPage : texts().ui_Previous
        .nextButton.toolTip     = paged ? appStrings().ui_NextPage : texts().ui_Next
        .refreshOverlayControl()
        if .paginationUnavailable
        {
            .status.setText(texts().ui_PagedUnavailable)
            .status.show()
        }

        var index = .chapter
        var count = .book.chapters.count
        if paged
        {
            let view = unwrap .view
            index = view.currentPage()
            count = view.pageCount()
        }

        if .steps.updateSteps(index, count)
        {
            .services.chromeChanged(me)
        }
    }

    internal mtd isPaged()->bool => .paged and .view and .view.pageCount() > 0

    mtd canPageChapter(index: u64)->bool => index < .book.chapters.count and
                                            .book.chapters[index].renditionLayout == .Reflowable

    mtd showPagedUnavailable()
    {
        .paginationUnavailable = true
        .status.setText(texts().ui_PagedUnavailable)
        .status.show()
    }

    mtd applyPagedModeIfReady()
    {
        if not .paged or not .view or .view.isLoading()
        {
            return
        }

        if .view.setHorizontalPagination(true) == .Unsupported
        {
            .paged = false
            .showPagedUnavailable()
            .refreshNavigation()
        }
        else
        {
            .refreshNavigation()
        }
    }

    internal mtd setPaged(enabled: bool)
    {
        if not .view or .chapter >= .book.chapters.count or not .resource.isEmpty()
        {
            return
        }

        if enabled
        {
            if not .canPageChapter(.chapter)
            {
                return
            }

            .paged = true
            .paginationUnavailable = false
            .status.hide()
            .applyPagedModeIfReady()
        }
        else
        {
            discard .view.setHorizontalPagination(false)
            .paged = false
            .paginationUnavailable = false
            .status.hide()
        }

        .refreshNavigation()
        .followReading()
    }

    internal mtd selectStep(index: u64)
    {
        if .isPaged()
        {
            let view = unwrap .view
            discard view.showPage(index)
            .refreshNavigation()
            .followReading()
        }
        else
        {
            .showChapter(index)
        }
    }

    internal mtd turn(delta: s32)
    {
        if .chapter >= .book.chapters.count
        {
            return
        }

        if .isPaged()
        {
            let view    = unwrap .view
            let current = view.currentPage()
            let count   = view.pageCount()
            if delta < 0 and current > 0
            {
                discard view.showPage(current - 1)
            }
            else if delta > 0 and current + 1 < count
            {
                discard view.showPage(current + 1)
            }

            .refreshNavigation()
            .followReading()
            return
        }

        if delta < 0 and .chapter > 0
        {
            .showChapter(.chapter - 1)
        }
        else if delta > 0 and .chapter + 1 < .book.chapters.count
        {
            .showChapter(.chapter + 1)
        }
    }

    internal mtd selectContents(index: u64)
    {
        if index >= .contents.count
        {
            return
        }

        let entry = ref .contents[index]
        .showChapter(entry.chapter, entry.fragment)
    }

    // Plain searches read one chapter per callback. Regex queries publish only after their
    // worker retires. Both keep offsets in source XHTML for HtmlView.
    internal mtd collectSearchMatches(query: string, options: Viewer.SearchOptions, progress: *u64, matches: *Array!{Viewer.SearchMatch})->bool
    {
        if .load.isPending()
        {
            return false
        }

        let first = not deref progress
        if first
        {
            .searchSkipped = false
            .regexSearch.clear()
        }

        let parsed = parseSearchQuery(query)
        let count  = .book.chapters.count
        if options.regularExpression
        {
            if first
            {
                let start = parsed.chapterOnly ? .chapter : 0_u64
                if not parsed.text.count or start >= count
                {
                    return true
                }

                .regexSearch.queue(parsed.text, options, start, parsed.chapterOnly ? start + 1 : count)
                deref progress = 1
            }

            return .regexSearch.poll(ref .book, matches, me)
        }

        let index = parsed.chapterOnly ? .chapter : deref progress
        if not parsed.text.count or index >= count
        {
            deref progress = count
            return true
        }

        deref progress = parsed.chapterOnly ? count : index + 1
        let path = Path.combine(.book.root, .book.chapters[index].path)
        .collectChapterMatches(path, index, parsed.text, options, matches)
        return deref progress >= count
    }

    mtd collectChapterMatches(path: string, index: u64, query: string, options: Viewer.SearchOptions, matches: *Array!{Viewer.SearchMatch})
    {
        let bytes  = catch File.readAllBytes(path, SearchChapterLimit) { .searchSkipped = true; return; }
        let source = catch chapterSearchText(bytes.toSlice()) { .searchSkipped = true; return; }
        Viewer.collectTextMatches(source, query, options, index, 0, 0, matches)
    }

    internal mtd revealSearchMatch(match: Viewer.SearchMatch, _: string)->bool
    {
        if match.major >= .book.chapters.count
        {
            return false
        }

        if not .view
        {
            return false
        }

        let sameChapter = match.major == .chapter and .resource.isEmpty()
        let previous    = sameChapter ? .currentVisit() : ReadingVisit{}
        let path        = Path.combine(.book.root, .book.chapters[match.major].path)
        let bytes       = catch File.readAllBytes(path, SearchChapterLimit) { return false }
        let source      = catch chapterSearchText(bytes.toSlice()) { return false }
        if not Viewer.isByteRangeInBounds(source.count, match.offset, match.length)
        {
            return false
        }

        if not sameChapter
        {
            .showChapter(match.major)
        }

        let revealed = .view.revealFileOffset(match.offset, source[match.offset until match.offset + match.length])
        if revealed and sameChapter
        {
            .history.visit(previous)
        }

        return revealed
    }

    mtd explainSearch(_: string)->String => .searchSkipped ? String.from(texts().ui_SearchIncomplete) : String{}

    internal mtd describeSearch(presentation: *Viewer.SearchPresentation)
    {
        presentation.placeholder = texts().ui_Search
        presentation.toolTip     = texts().ui_SearchTip
    }

    mtd readingStyle()->HtmlStyle
    {
        var result = HtmlStyle.theme()
        let fixed  = .book.chapters[.chapter].renditionLayout == .PrePaginated
        let zoom   = fixed ? 100 : .zoomPercent
        result.bodyFontSize = cast(u32, Math.max(Math.round(18.0 * cast(f32, zoom) / 100), 1))
        result.codeFontSize = cast(u32, Math.max(Math.round(14.0 * cast(f32, zoom) / 100), 1))

        // Fixed-layout pages and viewport-sized covers keep the full authored measure.
        result.fitPackagedSvg  = .chapter == 0 and .resource.isEmpty() and .book.calibreRasterCover
        result.maxContentWidth = fixed or result.fitPackagedSvg ? 0 : .columnWidth()
        return result
    }

    // Returns the measure of the reading column.
    mtd columnWidth()->f32 => .readingColumn == .Compact ? 520 : (.readingColumn == .Wide ? 900 : 680)

    // Returns the reading column, in surface coordinates: the margins beside it turn the chapters.
    internal mtd pageBounds()->Math.Rectangle
    {
        if not .view
        {
            return {}
        }

        let area  = .view.surfaceRect()
        let width = Math.min(area.width, .columnWidth())
        return {area.horzCenter() - width * 0.5, area.y, width, area.height}
    }

    internal mtd showChapter(index: u64, fragment: string = "", remember = true)
    {
        if index >= .book.chapters.count or fragment.count > 4096
        {
            return
        }

        if .resumeChapter != Swag.U64.Max and
           (.resumeIdentity != .fileIdentity or .fileIdentity != viewerFileIdentity(.fileName))
        {
            .rejectResumePosition()
        }

        .stopOverlay()
        let path = Path.combine(.book.root, .book.chapters[index].path)
        if index == .chapter and .resource.isEmpty() and .view
        {
            let previous = .currentVisit()
            if .view.navigateToFragment(Format.toString("#%", fragment))
            {
                if remember
                {
                    .history.visit(previous)
                }

                .fragment = fragment
                .finishPendingPosition()
                .followReading()
            }

            return
        }

        .showDocument(path, index, fragment, remember, "")
    }

    // Displays only a non-spine resource already catalogued as the target of an EPUB noteref.
    // The catalog is built from the book's own spine documents, so arbitrary archive links never
    // become document navigations.
    internal mtd showFootnote(sourceChapter: u64, path: string, fragment: string, remember = true)
    {
        if sourceChapter >= .book.chapters.count or
           fragment.count > 4096 or
           not .book.footnotes.find(sourceChapter, path, fragment)
        {
            return
        }

        let fullPath = Path.combine(.book.root, path)
        if .currentPath == fullPath and .view
        {
            let previous = .currentVisit()
            if .view.navigateToFragment(Format.toString("#%", fragment))
            {
                if remember
                {
                    .history.visit(previous)
                }

                .fragment = fragment
                .finishPendingPosition()
            }

            return
        }

        .showDocument(fullPath, sourceChapter, fragment, remember, path)
    }

    mtd showDocument(path: string, index: u64, fragment: string, remember: bool, resourcePath: string)
    {
        if .resumePositionPending and (index != .resumeChapter or resourcePath.count > 0)
        {
            .finishResumePosition()
        }

        .stopOverlay()
        if remember and .view
        {
            .history.visit(.currentVisit())
        }

        .stopTimer(ref .readingTimer)
        .pendingPosition = {}
        .fragment        = fragment
        .resource        = resourcePath

        .view?.hide()
        .view?.destroy()
        .chapter     = index
        .currentPath = path
        let inset = .themeMetrics().floating_Inset
        let isCoverFallback = index == 0 and not resourcePath.count and .book.coverFallback.status != .None
        if isCoverFallback
        {
            let source = .book.coverFallback.html()
            .view = HtmlView.createText(me, source.toString(), .readingStyle())
        }
        else
        {
            .view = HtmlView.createFile(me, path, .readingStyle(), .book.root.toString())
        }

        with let chapterView = .view
        {
            let chapter = me.book.chapters[index]
            if chapter.renditionLayout == .PrePaginated
            {
                let width  = chapter.viewportWidthDevice ? 0 : chapter.viewportWidth
                let height = chapter.viewportHeightDevice ? 0 : chapter.viewportHeight
                discard .setFixedViewport(width, height)
                discard .setFixedViewportZoom(me.zoomPercent)
            }

            .dockStyle   = .Center
            .margin      = {x: inset, y: inset, z: inset, w: inset}
            .linkHandler = func|panel = me|(_, url)->bool
            {
                panel.followLink(url)
                return true
            }

            .sigDocumentChanged += func|panel = me|(wnd)
            {
                panel.applyPagedModeIfReady()
                panel.restorePendingPosition()
                panel.restoreResumePosition()
                if panel.resource.isEmpty()
                {
                    panel.followReading()
                }

                let color = (assume cast(*HtmlView, wnd)).authoredCanvasBackground()
                if panel.canvasColor != color
                {
                    panel.canvasColor = color
                    panel.outline.setCanvasGround(panel, color)
                    panel.services.informationChanged(panel)
                }
            }

            // A closed outline catches up when opened. Resolve the status title once scrolling settles.
            .sigScrolled += func|panel = me|(_)
            {
                if panel.paged and
                   panel.view and
                   not panel.view.isLoading() and
                   panel.view.pageCount() == 0
                {
                    panel.paged = false
                    panel.showPagedUnavailable()
                    panel.refreshNavigation()
                }

                if panel.isPaged()
                {
                    panel.refreshNavigation()
                }

                if panel.outline.toggle.isChecked
                {
                    panel.outline.followReading()
                }
                else if panel.resource.isEmpty() and not panel.book.navigation.entries.isEmpty()
                {
                    if let timer = panel.readingTimer
                    {
                        timer.restart()
                    }
                    else
                    {
                        panel.readingTimer = panel.addTimer(120_ms)
                    }
                }
            }

            .sigLoadFailed += func|panel = me|(_, reason)
            {
                panel.services.failed(panel, reason)
            }
        }

        .outline.setCanvasGround(me, .view.authoredCanvasBackground())
        if not .view.failureReason.isEmpty()
        {
            .services.failed(me, .view.failureReason)
            return
        }

        .status.hide()
        .paginationUnavailable = false
        .applyLayout()
        if .paged
        {
            if resourcePath.count > 0
            {
                .paged = false
                .showPagedUnavailable()
            }
            else if not .canPageChapter(index)
            {
                .paged = false
                .status.hide()
            }
            else
            {
                .applyPagedModeIfReady()
            }
        }

        if resourcePath.count == 0 and
           index == .resumeChapter and
           .resumeIdentity == .fileIdentity and
           .fileIdentity == viewerFileIdentity(.fileName)
        {
            if .resumePositionVersion == 1
            {
                .resumePositionPending = true
                .restoreResumePosition()
            }
            else
            {
                if .resumeOffset != Swag.U64.Max
                {
                    discard .view.revealFileOffset(.resumeOffset, "")
                }

                .finishResumePosition()
            }
        }
        else
        {
            discard .view.navigateToFragment(Format.toString("#%", fragment))
        }

        .refreshNavigation()
        .followReading()
    }

    mtd followReading(markOutline = true)
    {
        let view = .view
        if not view or .chapter >= .book.chapters.count
        {
            return
        }

        let bookTitle = .book.metadata.title.isEmpty() ? texts().ui_Name : .book.metadata.title.toString()
        if not .resource.isEmpty()
        {
            .services.showDetails(me, bookTitle)
            return
        }

        let reading = view.readingOffset()
        let atEnd   = view.readingProgress() >= 1
        if markOutline
        {
            let entry = .readingEntry(view, .contents.toSlice(), reading, atEnd, includeEarlier: true)
            if entry != Swag.U64.Max
            {
                .outline.markReading(entry, atEnd: atEnd)
            }
        }

        let authored = .book.navigation.entries.toSlice()
        let entry    = .readingEntry(view, authored, reading, atEnd, includeEarlier: false)
        let title    = entry < authored.count ? authored[entry].title.toString() : ""
        if title.count and title != bookTitle
        {
            .services.showDetails(me, Format.toString("% · %", bookTitle, title))
        }
        else
        {
            .services.showDetails(me, bookTitle)
        }
    }

    // The start of the chapter and fragments at or above the text in view have been reached.
    // At the end, the selected fragment may stay below the first visible line.
    mtd readingEntry(view: *HtmlView, entries: [..] const NavigationEntry, reading: u64, atEnd, includeEarlier: bool)->u64
    {
        var entry        = Swag.U64.Max
        var entryChapter = Swag.U64.Max
        var entryOffset  = 0_u64
        for content, index in entries
        {
            if content.chapter > .chapter
            {
                continue
            }

            if content.chapter < .chapter
            {
                if includeEarlier and (entry == Swag.U64.Max or content.chapter >= entryChapter)
                {
                    entry        = index
                    entryChapter = content.chapter
                    entryOffset  = 0
                }

                continue
            }

            if content.fragment.isEmpty()
            {
                if entry == Swag.U64.Max or entryChapter < .chapter
                {
                    entry        = index
                    entryChapter = .chapter
                    entryOffset  = 0
                }

                continue
            }

            if atEnd and content.fragment == .fragment
            {
                entry        = index
                entryChapter = .chapter
                entryOffset  = Swag.U64.Max
                continue
            }

            let offset = reading != Swag.U64.Max ? view.fragmentOffset(content.fragment) : Swag.U64.Max
            if offset != Swag.U64.Max and
               offset <= reading and
               (entry == Swag.U64.Max or entryChapter < .chapter or offset >= entryOffset)
            {
                entry        = index
                entryChapter = .chapter
                entryOffset  = offset
            }
        }

        return entry
    }

    // A book link stays inside its spine. External URLs and escaping paths never reach the OS.
    internal mtd followLink(reference: string)
    {
        if .chapter >= .book.chapters.count
        {
            return
        }

        let sourcePath = .resource.isEmpty() ? .book.chapters[.chapter].path : .resource
        let target     = NavigationEntry.resolve(sourcePath, reference)
        for chapter, index in .book.chapters where chapter.path == target.path
        {
            .showChapter(index, target.fragment)
            return
        }

        // Keep links within an already authorized note usable without granting access to other
        // non-spine resources in the package.
        if not .resource.isEmpty() and target.path == .resource and target.fragment.count and .view
        {
            let previous = .currentVisit()
            if .view.navigateToFragment(Format.toString("#%", target.fragment))
            {
                .history.visit(previous)
                .fragment = target.fragment
                .finishPendingPosition()
            }

            return
        }

        .showFootnote(.chapter, target.path, target.fragment)
    }

    mtd currentVisit()->ReadingVisit
    {
        var result: ReadingVisit
        result.chapter  = .chapter
        result.fragment = .fragment
        result.resource = .resource
        result.paged    = .isPaged()
        if .pendingPosition.isValid()
        {
            result.position = .pendingPosition
        }
        else if .view
        {
            result.position = .view.readingPosition()
        }

        return result
    }

    mtd restorePendingPosition()
    {
        if not .pendingPosition.isValid() or not .view
        {
            return
        }

        if .view.restoreReadingPosition(.pendingPosition) or not .view.isLoading()
        {
            .finishPendingPosition()
        }
    }

    mtd finishPendingPosition()
    {
        .pendingPosition = {}
        .view?.enable()
        .view?.setPresentationOpacity(1)
    }

    mtd restoreVisit(visit: ReadingVisit)
    {
        .paged = visit.paged
        if visit.resource.isEmpty()
        {
            .showChapter(visit.chapter, visit.fragment, false)
        }
        else
        {
            .showFootnote(visit.chapter, visit.resource, visit.fragment, false)
        }

        .pendingPosition = visit.position
        .restorePendingPosition()
        if .pendingPosition.isValid() and .view
        {
            .view.setPresentationOpacity(0)
            .view.disable()
        }
    }

    internal mtd saveBookmark()
    {
        if not .view or .chapter >= .book.chapters.count
        {
            return
        }

        let current = .currentVisit()
        if not current.position.isValid()
        {
            return
        }

        .bookmark    = current
        .hasBookmark = true
    }

    internal mtd goToBookmark()
    {
        if not .hasBookmark or .bookmark.chapter >= .book.chapters.count
        {
            return
        }

        let previous = .currentVisit()
        .restoreVisit(.bookmark)
        .history.visit(previous)
    }

    internal mtd goBack()
    {
        if .history.canGoBack()
        {
            .restoreVisit(.history.back(.currentVisit()))
        }
    }

    internal mtd goForward()
    {
        if .history.canGoForward()
        {
            .restoreVisit(.history.forward(.currentVisit()))
        }
    }

    mtd handleHistoryKey(evt: *const KeyEvent)->bool
    {
        let direction = Viewer.historyKeyDirection(evt)
        if direction < 0
        {
            .sendCommandEvent("scope.epub.back")
        }
        else if direction > 0
        {
            .sendCommandEvent("scope.epub.forward")
        }

        return direction != 0
    }

    mtd applyReadingStyle()
    {
        if not .view
        {
            return
        }

        if .book.chapters[.chapter].renditionLayout == .PrePaginated
        {
            discard .view.setFixedViewportZoom(.zoomPercent)
            return
        }

        let passage = .view.readingPosition()
        .view.setDocumentStyle(.readingStyle())
        discard .view.restoreReadingPosition(passage)
    }

    internal mtd setZoom(percent: u32)
    {
        .zoomPercent = Viewer.clampZoom(percent)
        .applyReadingStyle()
        .zoomLabel.setText(Viewer.zoomText(.zoomPercent))
    }

    // Offers the zoom levels beside the zoom readout, with the one in force checked.
    mtd showZoomMenu()
    {
        Viewer.showZoomChoices(me, .zoomLabel, .zoomPercent, "scope.epub.setZoom")
    }

    internal mtd setReadingColumn(column: ReadingColumn)
    {
        if .readingColumn == column
        {
            return
        }

        .readingColumn = column
        .applyReadingStyle()
    }

    internal mtd describeLens(entries: *Viewer.LensEntries)
    {
        Viewer.describeZoomPresets(entries, "scope.epub.setZoom", .zoomPercent, me, func(view, percent) { view.setZoom(percent) })
        .steps.addPageJump(entries)

        // `:` and an ordinal address a page in Paged mode or a chapter in Flow mode.
        if entries.prefix == .Line
        {
            let typed = Latin1.trim(entries.query.toString())
            for c in typed where not Latin1.isDigit(c)
            {
                return
            }

            let number = catch StrConv.toU64(typed) { return; }
            var count  = .book.chapters.count
            if .isPaged()
            {
                let view = unwrap .view
                count = view.pageCount()
            }

            if not number or number > count
            {
                return
            }

            let title = .isPaged() ? Format.toString(appStrings().lens_GoToPage, number) : Format.toString(appStrings().lens_GoToChapter, number)
            let entry = entries.addOptionInvocation("scope.epub.goToPage", "page", typed, title, .GoTo)
            if entry
            {
                entry.lead = Format.toString("%", number)
            }

            return
        }

        entries.add(texts().ui_Back, .ChevronLeft, func|view = me|() { view.goBack() }, disabled: not .history.canGoBack(), defaultKey: {modifiers: .Alt, key: .Left}, bindId: "scope.epub.back")
        entries.add(texts().ui_Forward, .ChevronRight, func|view = me|() { view.goForward() }, disabled: not .history.canGoForward(), defaultKey: {modifiers: .Alt, key: .Right}, bindId: "scope.epub.forward")
        entries.add(texts().ui_Flow, .Outline, func|view = me|() { view.setPaged(false) }, checked: not .isPaged(), bindId: "scope.epub.flow")
        entries.add(texts().ui_Paged, .File, func|view = me|() { view.setPaged(true) }, checked: .isPaged(), disabled: not .view or not .canPageChapter(.chapter) or not .resource.isEmpty(), bindId: "scope.epub.paged")
        entries.add(texts().ui_SetBookmark,
                    .GoTo,
                    func|view = me|() { view.saveBookmark() },
                    disabled: not .view or .chapter >= .book.chapters.count,
                    defaultKey: {modifiers: Input.KeyModifiers.Control | .Shift, key: .B},
                    bindId: "scope.epub.setBookmark")
        if .hasBookmark
        {
            let bookmark = .bookmark
            let chapter  = bookmark.chapter + 1
            entries.add(Format.toString(texts().ui_GoToBookmark, chapter),
                        .GoTo,
                        func|view = me|() { view.goToBookmark() },
                        disabled: bookmark.chapter >= .book.chapters.count,
                        defaultKey: {modifiers: Input.KeyModifiers.Control | .Alt, key: .B},
                        bindId: "scope.epub.goToBookmark")
        }

        .steps.addPageTurn(entries, -1, texts().ui_Previous, {.Control, .PageUp})
        .steps.addPageTurn(entries, 1, texts().ui_Next, {.Control, .PageDown})
        if .hasMediaOverlay()
        {
            let active = .overlayPlaying or .overlayPendingCue != Swag.U64.Max
            entries.add(active ? texts().ui_PauseReading : texts().ui_ReadAloud,
                        active ? .Pause : .Play,
                        func|view = me|() { view.toggleOverlay() },
                        defaultKey: {modifiers: .None, key: .Space},
                        bindId: "scope.epub.readAloud")
            if .overlayPlaying or .overlayCueIndex != Swag.U64.Max
            {
                entries.add(texts().ui_StopReading, .Stop, func|view = me|() { view.stopOverlay() }, bindId: "scope.epub.stopReading")
            }
        }

        entries.addZoom(.In, .zoomPercent, func|view = me|() { view.setZoom(Viewer.zoomIn(view.zoomPercent)) })
        entries.addZoom(.Out, .zoomPercent, func|view = me|() { view.setZoom(Viewer.zoomOut(view.zoomPercent)) })
        entries.addZoom(.Reset, .zoomPercent, func|view = me|() { view.setZoom(100) })
        entries.add(appStrings().cmd_ZoomMenu, .ZoomLevels, func|view = me|() { view.showZoomMenu() }, bindId: "scope.epub.zoomMenu")
        entries.add(texts().ui_CompactColumn, .Wrap, func|view = me|() { view.setReadingColumn(.Compact) }, checked: .readingColumn == .Compact, bindId: "scope.epub.compactColumn")
        entries.add(texts().ui_ComfortableColumn, .Wrap, func|view = me|() { view.setReadingColumn(.Comfortable) }, checked: .readingColumn == .Comfortable, bindId: "scope.epub.comfortableColumn")
        entries.add(texts().ui_WideColumn, .Wrap, func|view = me|() { view.setReadingColumn(.Wide) }, checked: .readingColumn == .Wide, bindId: "scope.epub.wideColumn")
    }

    internal mtd retire()->bool
    {
        let audioRetired  = .overlayLoad.retire()
        let searchRetired = .regexSearch.retire()
        if not audioRetired or not searchRetired
        {
            return false
        }

        .stopTimer(ref .readingTimer)
        .stopTimer(ref .overlayTimer)
        .destroyOverlayVoice()
        .overlayReader.close()
        .overlaySoundFile = {}
        if .overlayEngineAcquired
        {
            Sound.releaseEngine()
            .overlayEngineAcquired = false
        }

        return .load.retire()
    }

    mtd opDrop()
    {
        // A direct teardown joins both readers before Book drops its extracted files.
        .overlayLoad.task.cancel()
        .regexSearch.clear()
        .overlayLoad.task.wait()
        .regexSearch.task.wait()
    }

    func create(host: Viewer.Host)->*Panel
    {
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.epub")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .services        = host.services()
            .fileName        = String.from(host.fileName())
            .fileIdentity    = viewerFileIdentity(host.fileName())
        }

        let metrics  = result.themeMetrics()
        let commands = host.createCommandGroup(Viewer.pageArrowsWidth(metrics) + Viewer.themeActionButtonSize(metrics) + metrics.action_Gap)
        let readings = host.createInfoGroup(Viewer.PageReadoutWidth + Viewer.ZoomSlotWidth)
        with result.readAloudButton = Viewer.createActionButton(commands, .Play, .Toggle)
        {
            .dockStyle  = .Left
            .toolTip    = texts().ui_ReadAloudTip
            .sigPressed += func|view = result|(_) { view.sendCommandEvent("scope.epub.readAloud") }
        }

        result.steps.bindCommands(result, "scope.epub.previous", "scope.epub.next", "scope.epub.goToPage")
        result.chapterLabel = result.steps.createReading(commands, readings, "scope.epub.page", .Chapter, func|view = result|(dir) { view.turn(dir) }, func|view = result|(index) { view.selectStep(index) })

        with result.zoomLabel = Viewer.createZoomButton(readings, "scope.epub.zoom", appStrings().cmd_ZoomMenu)
        {
            .sigPressed += func|view = result|(_) { view.sendCommandEvent("scope.epub.zoomMenu") }
        }

        result.zoomLabel.setText(Viewer.zoomText(result.zoomPercent))
        result.overlayTimer = result.addTimer(33_ms)
        result.status       = Viewer.createLoadingLabel(result, texts().ui_Preparing)
        result.status.setLocalizedText(ref texts().ui_Preparing)

        result.edges.attach(result, ref result.steps, func|view = result|()->Math.Rectangle => view.pageBounds())
        result.hookOnChildEvent = func|result|(_, evt)
        {
            if result.edges.claim(evt)
            {
                return true
            }

            if evt is KeyEvent as key
            {
                if result.handleHistoryKey(key)
                {
                    return true
                }

                let direction = Viewer.pageKeyDirection(key)
                if direction
                {
                    result.steps.turn(direction)
                    return true
                }
            }

            let zoom = Viewer.requestedZoom(evt, result.zoomPercent)
            if zoom
            {
                result.setZoom(zoom)
                return true
            }

            return false
        }

        result.refreshNavigation()
        result.applyLayout()
        return result
    }
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    view.outline             = DocumentOutline.create(host)
    view.outline.sigSelected += func|view|(_, target) { view.selectContents(target) }
    view.outline.follow      = func|view|() { view.followReading() }
    view.load.start(func|view|()->Book fail
    {
        return try Book.load(view.fileName, func|view|(progress) { view.publishLoadingProgress(progress) })
    },
                    view)
    with var search: Viewer.SearchApi
    {
        .collectMatches = func|view|(query, options, progress, matches)->bool
        {
            return view.collectSearchMatches(query, options, progress, matches)
        }

        .revealMatch = func|view|(match, query)->bool
        {
            return view.revealSearchMatch(match, query)
        }

        .matchBounds = func|view|(match, bounds)->bool
        {
            if not view.view or match.major != view.chapter
            {
                return false
            }

            return view.view.searchMatchRect(bounds)
        }

        .clear = func|view|()
        {
            view.regexSearch.clear()
            if view.view
            {
                view.view.clearSearch()
            }
        }

        .reportRegexSearch = func|view|()->Viewer.RegexSearchReport
        {
            return view.regexSearch.report
        }

        .describe      = func|view|(presentation) => view.describeSearch(presentation)
        .explainSearch = func|view|(query)->String
        {
            return view.explainSearch(query)
        }
    }

    host.setSearch(search)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })
    with var lifecycle: Viewer.LifecycleApi
    {
        .isLoading           = func|view|()->bool => view.load.isPending() or (view.view?.isLoading() orelse false)
        .needsLoadingOverlay = func|view|()->bool => view.load.isPending()
        .readLoadingProgress = func|view|()->Viewer.LoadingProgress => view.readLoadingProgress()
        .retire              = func|view|()->bool => view.retire()
    }

    host.setLifecycle(lifecycle)
}
