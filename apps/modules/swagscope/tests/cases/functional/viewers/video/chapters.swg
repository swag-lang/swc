#global private

using Core, Gui, Pixel, Video, Audio, Viewers

func chapterMarks(starts: [..] const f64, end: f64)->Film.ChapterMarks
{
    var chapters: Array!{ChapterInfo}
    for start, index in starts
    {
        chapters.add(ChapterInfo{startSeconds: start, endSeconds: index + 1 < starts.count ? starts[index + 1] : end, isEnabled: true})
    }

    return Film.ChapterMarks.create(chapters.toSlice(), end)
}

// Hidden chapters are left out silently; one outside the film and an overlap are reported.
#test
{
    let chapters = [ChapterInfo{title: "Late", startSeconds: 5, endSeconds: 8, isEnabled: true},
                    ChapterInfo{title: "Early", startSeconds: 1, endSeconds: 6, isEnabled: true},
                    ChapterInfo{title: "Hidden", startSeconds: 2, endSeconds: 3, isEnabled: true, isHidden: true},
                    ChapterInfo{title: "Outside", startSeconds: 10, endSeconds: 11, isEnabled: true},
                    ChapterInfo{title: "Second", edition: 3, startSeconds: 0, endSeconds: 4, isEnabled: true}]
    let marks = Film.ChapterMarks.create(chapters, 10)
    Swag.require(marks.hasSkippedChapters and
                 marks.hasOverlaps and
                 marks.warning() == Film.texts().ui_ChaptersSkipped)
    Swag.require(marks.editions.count == 2 and
                 marks.list().count == 2 and
                 marks.title(0) == "Early" and
                 marks.title(1) == "Late")
    Swag.require(Film.ChapterMarks.create(chapters[until 3], 10).warning() == Film.texts().ui_ChaptersOverlap)
    Swag.require(chapterMarks([0.0, 4], 9).warning().count == 0)

    // A chapter of another file is named apart, since nothing here plays it.
    let linked = Film.ChapterMarks.create([ChapterInfo{title: "Prologue", startSeconds: 1, endSeconds: 1, isEnabled: true, isElsewhere: true},
                                           ChapterInfo{title: "Here", startSeconds: 1, endSeconds: 6, isEnabled: true}],
                                          10)
    Swag.require(linked.list().count == 1 and
                 linked.elsewhere.count == 1 and
                 linked.elsewhere[0] == "Prologue" and
                 not linked.warning().count)
}

// Steps between chapters: a step back restarts a chapter that has played, and the ends hold.
#test
{
    let marks = chapterMarks([1.0, 4, 10], 20)
    Swag.require(marks.playing(0.5) == Film.NoChapter and
                 marks.next(0.5) == 0 and
                 marks.previous(0.5) == Film.NoChapter)
    Swag.require(marks.playing(4) == 1 and marks.playing(3.9999) == 0)
    Swag.require(marks.next(4) == 2 and marks.next(10) == Film.NoChapter)
    Swag.require(marks.previous(5) == 0 and marks.previous(8) == 1 and marks.previous(2) == 0)
    Swag.require(marks.title(1) == "Chapter 2" and marks.titleAt(0.5).isEmpty())

    let none: Film.ChapterMarks
    Swag.require(none.list().count == 0 and none.next(0) == Film.NoChapter and none.previous(9) == Film.NoChapter)
}

func openChapterFilm(host: *Testing.HeadlessHost, fileName: string)->*Film.Panel
{
    let window = framedViewerWindow(host, fileName, false)
    let view   = assume cast(*Film.Panel, window.currentView)
    pinVideoFrame(view, 0)
    view.setFocus()
    return view
}

// Presses a key on the focused film and requires the frame it leads to.
func pressChapterKey(host: *Testing.HeadlessHost, view: *Film.Panel, frame: u64, key: Input.Key, modifiers: Input.KeyModifiers = None)
{
    host.keyPress(key, modifiers)
    waitForVideoFrame(view)
    view.refreshTime()
    Swag.require(view.frameIndex == frame, Format.toString("% leads to frame % and not %", key, view.frameIndex, frame))
}

// A film's chapters mark its timeline, name the time, answer the page keys, and join the seek history.
#test
{
    let savedHints = Film.g_PlaybackHintUses
    defer Film.g_PlaybackHintUses = savedHints
    Film.g_PlaybackHintUses = 3
    var host: Testing.HeadlessHost
    let view = openChapterFilm(ref host, scopeTestFixturePath("chapters/chapter-editions.mkv"))
    Swag.require(view.chapters.edition == 0 and
                 view.chapters.editions.count == 2 and
                 view.chapters.list().count == 4)
    Swag.require(view.timeline.chapters.count == 2 and
                 view.timeline.chapters[0] == 3 and
                 view.timeline.chapters[1] == 6.25)
    Swag.require(view.bottomVeil.chapter == "Harbour" and view.chapters.titleAt(4) == "La traversée")

    // The chapter starts between two pictures: the first one inside it is shown, so a second step advances.
    pressChapterKey(ref host, view, 30, .PageDown)
    pressChapterKey(ref host, view, 63, .PageDown)
    Swag.require(view.bottomVeil.chapter == "Return")
    pressChapterKey(ref host, view, 63, .PageDown)
    pressChapterKey(ref host, view, 30, .PageUp)

    // History walks the jumps back and forward, and a new jump forgets the ones ahead.
    pressChapterKey(ref host, view, 63, .Left, .Alt)
    pressChapterKey(ref host, view, 30, .Left, .Alt)
    pressChapterKey(ref host, view, 63, .Right, .Alt)
    view.jumpTo(1)
    waitForVideoFrame(view)
    view.refreshTime()
    Swag.require(view.frameIndex == 10 and not view.seekHistory.canGoForward())
    pressChapterKey(ref host, view, 10, .Right, .Alt)

    // The other edition brings its own marks; its commands address chapters by number.
    view.selectNamedEdition(["edition: 2"])
    Swag.require(view.timeline.chapters.count == 3 and view.bottomVeil.chapter == "Harbour")
    view.goToNamedChapter(["chapter: 4"])
    waitForVideoFrame(view)
    view.refreshTime()
    Swag.require(view.frameIndex == 90 and view.bottomVeil.chapter == "Landfall")
    view.goToNamedChapter(["chapter: 5"])
    view.selectNamedEdition(["edition: 9"])
    Swag.require(view.frameIndex == 90 and view.chapters.edition == 1)
}

// Without chapters the page keys stay with the window and the lens offers no list at rest.
#test
{
    let file = expect videoPreviewFile("scope-no-chapters-", ".y4m", 8)
    defer catch File.delete(file)
    var host: Testing.HeadlessHost
    let view = openChapterFilm(ref host, file)
    var evt  = KeyEvent{kind: .Pressed, key: .PageDown}
    view.itf.onKeyEvent(ref evt)
    Swag.require(not evt.accepted and view.frameIndex == 0)
    Swag.require(view.timeline.chapters.isEmpty() and view.bottomVeil.chapter.isEmpty())

    var results: Lens.Results
    var entries = Viewer.LensEntries.create(ref results, "Video", host.theme)
    view.describeLens(ref entries)
    for ref entry in results.sections[0]!.entries
    {
        Swag.require(entry.title != Film.texts().cmd_Chapters)
    }
}
