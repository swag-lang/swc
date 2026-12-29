#global internal
#global namespace Viewers.Film

using Core, Gui

// Names the absence of a chapter under the playhead.
const NoChapter = Swag.U64.Max

// The previous-chapter command restarts the current chapter once it has played this long.
private const ChapterRestartSeconds = 3.0

// A frame time and a chapter time are rounded separately on their way to seconds.
private const ChapterTimeTolerance = 0.000_001

// A chapter may run this far into the following one before the two are said to overlap.
private const ChapterOverlapTolerance = 0.001

// Levels told apart when looking for overlaps; deeper ones share the last.
private const ChapterLevels = 16_u32

// The chapters of a film, by edition and start time, and the edition a reader chose among them.
struct ChapterMarks
{
    editions:           Array!{Array!{Video.ChapterInfo}}     // The container's default edition comes first.
    elsewhere:          Array!{String}     // Chapters that play another file, by title.
    edition:            u64
    hasSkippedChapters: bool     // Some chapters start outside the film.
    hasOverlaps:        bool     // Some chapters end after the following one of their level starts.
}

// Collects the chapters of an opened film.
func readChapterMarks(video: *const Video.Reader)->ChapterMarks
{
    var chapters: Array!{Video.ChapterInfo}
    for index in video.chapterCount()
    {
        if let chapter = video.chapter(index)
        {
            chapters.add(deref chapter)
        }
    }

    return ChapterMarks.create(chapters.toSlice(), video.durationInSeconds())
}

impl ChapterMarks
{
    // Keeps the chapters to list among those a container declares for a film of `duration` seconds,
    // or of unknown length when it is zero.
    func create(chapters: [..] const Video.ChapterInfo, duration: f64)->ChapterMarks
    {
        var result: #returntype
        var source = NoChapter
        for chapter in chapters where not chapter.isHidden and chapter.isEnabled
        {
            if chapter.isElsewhere
            {
                result.elsewhere.add(chapter.title.isEmpty() ? Format.toString("%", chapter.id) : chapter.title)
                continue
            }

            if chapter.startSeconds < 0 or duration > 0 and chapter.startSeconds >= duration
            {
                result.hasSkippedChapters = true
                continue
            }

            // Chapters of one edition follow each other; an edition with nothing to list is not offered.
            if result.editions.isEmpty() or source != chapter.edition
            {
                source = chapter.edition
                result.editions.add({})
            }

            result.editions.backPtr().add(chapter)
        }

        for ref edition in result.editions
        {
            edition.sort(func(a, b)->s32
            {
                return a.startSeconds != b.startSeconds ? a.startSeconds <=> b.startSeconds : a.depth <=> b.depth
            })

            var ends: [ChapterLevels] f64
            for chapter in edition
            {
                let level = Math.min(chapter.depth, ChapterLevels - 1)
                result.hasOverlaps = result.hasOverlaps or ends[level] > chapter.startSeconds + ChapterOverlapTolerance
                ends[level]        = chapter.endSeconds
            }
        }

        return result
    }

    // Returns the chapters of the chosen edition by start time.
    mtd const list()->[..] const Video.ChapterInfo
    {
        return .edition < .editions.count ? .editions[.edition].toSlice() : []
    }

    // Returns the last chapter that has started at `seconds`, whether or not it has ended.
    mtd const lastStarted(seconds: f64)->u64
    {
        let chapters = .list()
        var low      = 0_u64
        var high     = chapters.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if chapters[middle].startSeconds <= seconds + ChapterTimeTolerance
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low ? low - 1 : NoChapter
    }

    // Returns the innermost chapter playing at `seconds`, or [[NoChapter]] between two of them.
    mtd const playing(seconds: f64)->u64
    {
        let chapters = .list()
        let last     = .lastStarted(seconds)
        if last == NoChapter
        {
            return NoChapter
        }

        // A nested chapter that has ended leaves the one that holds it.
        for index in reversed(last + 1)
        {
            if seconds < chapters[index].endSeconds or index + 1 == chapters.count
            {
                return index
            }

            if not chapters[index].depth
            {
                break
            }
        }

        return NoChapter
    }

    // Returns the first chapter starting after `seconds`, or [[NoChapter]] past the last one.
    mtd const next(seconds: f64)->u64
    {
        let last  = .lastStarted(seconds)
        let index = last == NoChapter ? 0 : last + 1
        return index < .list().count ? index : NoChapter
    }

    // Returns the chapter a step back leads to: the start of the current one once it has played for
    // a while, and otherwise the one before it.
    mtd const previous(seconds: f64)->u64
    {
        let chapters = .list()
        let current  = .lastStarted(seconds)
        if current == NoChapter or seconds - chapters[current].startSeconds > ChapterRestartSeconds
        {
            return current
        }

        let before = .lastStarted(chapters[current].startSeconds - 2 * ChapterTimeTolerance)
        return before == NoChapter ? current : before
    }

    // Returns the authored title of a chapter, or its number.
    mtd const title(index: u64)->String
    {
        let title = ref .list()[index].title
        return title.isEmpty() ? Format.toString(texts().ui_ChapterNumber, index + 1) : deref title
    }

    // Returns the title of the chapter playing at `seconds`, or empty.
    mtd const titleAt(seconds: f64)->String
    {
        let index = .playing(seconds)
        return index == NoChapter ? {} : .title(index)
    }

    func editionTitle(index: u64)->String => Format.toString(texts().ui_EditionNumber, index + 1)

    // Returns what the reader should know of the marks that were left out or overlap, or empty.
    mtd const warning()->string
    {
        if .hasSkippedChapters
        {
            return texts().ui_ChaptersSkipped
        }

        return .hasOverlaps ? texts().ui_ChaptersOverlap : ""
    }
}

private struct ChapterOptions
{
    #[CommandLine.ArgParams(help: "Number of the chapter, from 1.")]
    chapter: u64
}

private struct EditionOptions
{
    #[CommandLine.ArgParams(help: "Number of the edition, from 1.")]
    edition: u64
}

impl Panel
{
    // Shows the chapters of the chosen edition on the timeline.
    mtd refreshChapterMarks()
        where ends any VideoTimeline.chapters
    {
        .timeline.chapters.clear()
        for chapter in .chapters.list() where chapter.startSeconds > 0
        {
            .timeline.chapters.add(cast(f32, chapter.startSeconds))
        }

        .timeline.invalidate()
        .chapterShown = Swag.U64.Max - 1
        .refreshChapter()
    }

    // Names the chapter being played beside the time.
    mtd refreshChapter()
    {
        let index = .chapters.playing(.currentSeconds())
        if index == .chapterShown
        {
            return
        }

        .chapterShown       = index
        .bottomVeil.chapter = index == NoChapter ? {} : .chapters.title(index)
        .bottomVeil.invalidate()
    }

    // Shows the first picture of a chapter: a picture that starts before it belongs to the previous one.
    mtd goToChapter(index: u64)
        where ends .seekHistory.backVisits
    {
        if not .hasFrame or index >= .chapters.list().count
        {
            return
        }

        let start = .chapters.list()[index].startSeconds
        let count = .video.frameCount()
        var frame = .video.frameAtTime(start)
        if .frameSeconds(frame) + ChapterTimeTolerance < start
        {
            frame += 1
        }

        .goToFrame(count ? Math.min(frame, count - 1) : frame)
        .pointerMoved()
    }

    mtd stepChapter(forward: bool)
        where ends .seekHistory.backVisits
    {
        let seconds = .currentSeconds()
        .goToChapter(forward ? .chapters.next(seconds) : .chapters.previous(seconds))
    }

    mtd canStepChapter(forward: bool)->bool
    {
        if not .hasFrame
        {
            return false
        }

        let seconds = .currentSeconds()
        return (forward ? .chapters.next(seconds) : .chapters.previous(seconds)) != NoChapter
    }

    mtd selectEdition(index: u64)
        where ends any VideoTimeline.chapters
    {
        if index < .chapters.editions.count
        {
            .chapters.edition = index
            .refreshChapterMarks()
        }
    }

    mtd goToNamedChapter(arguments: [..] const string)
        where ends .seekHistory.backVisits
    {
        var options: ChapterOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if options.chapter
        {
            .goToChapter(options.chapter - 1)
        }
    }

    mtd selectNamedEdition(arguments: [..] const string)
        where ends any VideoTimeline.chapters
    {
        var options: EditionOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if options.edition
        {
            .selectEdition(options.edition - 1)
        }
    }

    // Offers the chapters to the lens and to tools: the steps, the list, and each chapter by name.
    mtd describeChapterCommands(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        let local    = texts()
        let chapters = .chapters.list()
        let editions = .chapters.editions.count
        let ready    = .hasFrame and chapters.count != 0
        entries.addArgumentCommand(FilmCommands.Chapter,
                                   local.ui_OptionChapters,
                                   .Rows,
                                   func|view = me|(args) { view.goToNamedChapter(args) },
                                   disabled: not ready,
                                   list: false,
                                   argumentHelp: "Use chapter: with a one-based chapter number of the selected edition.",
                                   argumentType: ChapterOptions)
        entries.addArgumentCommand(FilmCommands.Edition,
                                   local.ui_OptionEdition,
                                   .Rows,
                                   func|view = me|(args) { view.selectNamedEdition(args) },
                                   disabled: not ready or editions < 2,
                                   list: false,
                                   argumentHelp: "Use edition: with a one-based edition number.",
                                   argumentType: EditionOptions)

        // At rest the lens offers the list only for a film that has one.
        let resting = entries.query.isEmpty() and
                      not entries.collectingShortcuts and
                      not entries.collectingCommands
        if resting and not ready
        {
            return
        }

        entries.add(local.cmd_Chapters, .Rows, func|view = me|() { view.showChoices(view.optionsButton, func|view|(page) { view.describeChapters(page) }) }, disabled: not ready, bindId: FilmCommands.Chapters)
        if resting
        {
            return
        }

        entries.add(local.cmd_PreviousChapter, .ChevronLeft, func|view = me|() { view.stepChapter(false) }, disabled: not .canStepChapter(false), defaultKey: {modifiers: .None, key: .PageUp}, bindId: FilmCommands.PreviousChapter)
        entries.add(local.cmd_NextChapter, .ChevronRight, func|view = me|() { view.stepChapter(true) }, disabled: not .canStepChapter(true), defaultKey: {modifiers: .None, key: .PageDown}, bindId: FilmCommands.NextChapter)
        if not ready
        {
            return
        }

        let current = .chapters.playing(.currentSeconds())
        for index in chapters.count
        {
            let title = Format.toString("% · %", local.ui_OptionChapters, .chapters.title(index))
            entries.addOptionInvocation(FilmCommands.Chapter, "chapter", Format.toString("%", index + 1), title, .Rows, checked: index == current)
        }

        for index in editions where editions > 1
        {
            let title = Format.toString("% · %", local.ui_OptionEdition, ChapterMarks.editionTitle(index))
            entries.addOptionInvocation(FilmCommands.Edition, "edition", Format.toString("%", index + 1), title, .Rows, checked: index == .chapters.edition)
        }
    }

    // Lists the chapters with their start times, after the edition they belong to.
    mtd describeChapters(page: *OptionSheet.Page)
    {
        let local   = texts()
        let icon    = themeRowIconSize(.themeMetrics())
        let warning = .chapters.warning()
        page.title = local.ui_OptionChapters
        if warning.count
        {
            page.addAction(warning, func() {}, disabled: true, icon: .theme().icon(.Warning, icon))
        }

        for title in .chapters.elsewhere
        {
            page.addAction(Format.toString(local.ui_ChapterElsewhere, title), func() {}, disabled: true, icon: .theme().icon(.Warning, icon))
        }

        if .chapters.editions.count > 1
        {
            page.addLink(local.ui_OptionEdition,
                         ChapterMarks.editionTitle(.chapters.edition),
                         func|view = me|(editions)
                         {
                             for index in view.chapters.editions.count
                             {
                                 editions.addChoice(ChapterMarks.editionTitle(index),
                                                    index == view.chapters.edition,
                                                    func|view, index|() { view.sendCommand!{EditionOptions}(FilmCommands.Edition, {edition: index + 1}) })
                             }
                         },
                         .theme().icon(.Rows, icon))
        }

        let current = .chapters.playing(.currentSeconds())
        for chapter, index in .chapters.list()
        {
            // An em of indent per level keeps a nested title under the one that holds it.
            var label: String
            for _ in chapter.depth
            {
                label += "\u2003"
            }

            label += .chapters.title(index)
            page.addChoice(label,
                           index == current,
                           func|view = me, index|()
                           {
                               view.sendCommand!{ChapterOptions}(FilmCommands.Chapter, {chapter: index + 1})
                           },
                           reading: Viewer.timeText(chapter.startSeconds))
        }
    }

    // Counts the chapters on the technical sheet, with what the film declares wrong about them.
    mtd describeChapterInformation(sheet: *InfoSheet)
        where ends sheet
    {
        let warning = .chapters.warning()
        if .chapters.editions.isEmpty() and .chapters.elsewhere.isEmpty() and not warning.count
        {
            return
        }

        let local = texts()
        sheet.addSection(local.ui_OptionChapters)
        for index in .chapters.editions.count
        {
            let name = .chapters.editions.count > 1 ? ChapterMarks.editionTitle(index) : String.from(local.ui_ChapterCount)
            sheet.addReading(name, Format.toString("%", .chapters.editions[index].count))
        }

        for title in .chapters.elsewhere
        {
            sheet.addNote(Format.toString(local.ui_ChapterElsewhere, title))
        }

        if warning.count
        {
            sheet.addNote(warning)
        }
    }
}
