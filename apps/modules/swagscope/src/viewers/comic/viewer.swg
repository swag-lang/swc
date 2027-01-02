#global internal
#global namespace Viewers.Comic

using Core, Pixel, Gui

// Offers a sequence of image pages for a comic-book archive, ZIP or RAR.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "comic"
        .staticName   = "Comic book"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Comic)
        .create       = ref createViewer
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "cbz/sample.cbz"
        .addSelectors(".cbz;.cbr")
    }

    return result
}

// The same first page the comic reader opens supplies the Explorer cover. A cover needs only the
// page order, so what the book says of itself is not read.
private func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    let book  = try Book.loadPages(fileName)
    let entry = ref book.archive.entries[book.pages[0]]
    if entry.uncompressedSize > 32 * 1024 * 1024_u64
    {
        fail Errors.UnsupportedFormatError{"comic page exceeds the thumbnail budget"}
    }

    let bytes = try Archive.Zip.loadEntry(fileName, entry)
    if Path.lowercaseExtension(entry.path) == ".svg"
    {
        let drawing = try Svg.Drawing.parse(cast(string, bytes.toSlice()))
        let largest = Math.max(drawing.width, drawing.height, 1)
        let scale   = Math.min(cast(f32, maxSide) / largest, 1)
        return drawing.rasterize(cast(s32, Math.max(Math.round(drawing.width * scale), 1)),
                                 cast(s32, Math.max(Math.round(drawing.height * scale), 1)),
                                 2)
    }

    var image = try Image.decode(entry.path, bytes.toSlice(), {useDisplayColors: true})
    image.orient(Exif.orientationOf(image.metadata.toSlice()))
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

// What the `ComicInfo.xml` of a book says of it: the common fields, as written.
struct ComicInfo
{
    title:       String
    series:      String
    number:      String
    volume:      String
    writer:      String
    penciller:   String
    publisher:   String
    year:        String
    rightToLeft: bool     // The book is a manga read from right to left.
}

impl ComicInfo
{
    // Reads the fields of a `ComicInfo.xml` document; an unknown or damaged element is passed over.
    func read(source: string)->ComicInfo
    {
        var result: #returntype
        var scanner = Package.Scanner.create(source)
        var token:  Package.Token
        var depth   = 0_u32
        var field:  String
        while scanner.next(ref token)
        {
            switch token.kind
            {
            case .Start:
                if token.empty
                {
                    break
                }

                depth += 1
                if depth == 2
                {
                    field = token.name
                }

            case .End:
                if depth
                {
                    depth -= 1
                }

                field.clear()

            case .Text:
                if depth != 2 or field.isEmpty()
                {
                    break
                }

                let text = Latin1.trim(token.text.toString())
                switch field.toString()
                {
                case "Title":     result.title = text
                case "Series":    result.series = text
                case "Number":    result.number = text
                case "Volume":    result.volume = text
                case "Writer":    result.writer = text
                case "Penciller": result.penciller = text
                case "Publisher": result.publisher = text
                case "Year":      result.year = text
                case "Manga":     result.rightToLeft = text == "YesAndRightToLeft"
                }
            }
        }

        return result
    }

    // Reports whether the book says nothing the sheet writes.
    mtd const isEmpty()->bool
    {
        for value in [.title.toString(), .series.toString(), .number.toString(), .volume.toString(), .writer.toString(), .penciller.toString(), .publisher.toString(), .year.toString()] where value.count
        {
            return false
        }

        return true
    }

    // Appends what the book says of itself to the information sheet, under its own names.
    mtd const describe(data: *MediaInfoData)
        where ends data.rows
    {
        if not .title.isEmpty()
        {
            data.add(.Title, .title)
        }

        if not .writer.isEmpty()
        {
            data.add(.Author, .writer)
        }

        let labels = texts()
        for row in [{name: labels.ui_Series, value: .series.toString()}, {name: labels.ui_Number, value: .number.toString()},
                    {name: labels.ui_Volume, value: .volume.toString()}, {name: labels.ui_Penciller, value: .penciller.toString()}] where row.value.count
        {
            data.addText(row.name, row.value)
        }

        if not .publisher.isEmpty()
        {
            data.add(.Publisher, .publisher)
        }

        if not .year.isEmpty()
        {
            data.add(.Published, .year)
        }
    }
}

// The largest `ComicInfo.xml` read; the metadata of a book is a few kilobytes.
const ComicInfoLimit = 256_u64 * 1024

// Reports a member that holds macOS file attributes under an image name: the `__MACOSX` tree a
// macOS ZIP carries, and any AppleDouble `._` file.
func isMacMetadata(path: string)->bool
{
    return Utf8.startsWith(path, "__MACOSX/") or
           Utf8.contains(path, "/__MACOSX/") or
           Utf8.startsWith(Path.fileName(path), "._")
}

// The archive and its image entries in natural reading order, with what the book says of itself.
struct Book
{
    archive:      Archive.Zip
    pages:        Array!{u64}
    info:         ComicInfo
    fileIdentity: String
}

impl Book
{
    // Lists decodable images; non-image members of the archive are not reading pages, and neither
    // are the AppleDouble members macOS adds. What the book says of itself is left empty:
    // `Book.load` reads it too.
    func loadPages(fileName: string)->Book fail
    {
        var result: #returntype
        result.archive = try Archive.Zip.load(fileName)
        for ref entry, index in result.archive.entries where not entry.isDirectory and
                                                             not isMacMetadata(entry.path) and
                                                             (Image.canLoad(entry.path) or Path.lowercaseExtension(entry.path) == ".svg")
        {
            result.pages.add(index)
        }

        if result.pages.isEmpty()
        {
            fail Errors.InvalidFormatError{texts().err_NoPages}
        }

        let archive = ref result.archive
        result.pages.sort(func|archive|(a, b)->s32 => Text.compareNames(archive.entries[a].path, archive.entries[b].path))
        return result
    }

    // Lists the reading pages, then reads what the book says of itself: a `ComicInfo.xml` at the
    // root of the book describes it; one that cannot be read says nothing.
    func load(fileName: string)->Book fail
    {
        let identity = viewerFileIdentity(fileName)
        var result   = try Book.loadPages(fileName)
        for ref entry in result.archive.entries where not entry.isDirectory and
                                                      entry.uncompressedSize <= ComicInfoLimit and
                                                      Utf8.compare(entry.path, "ComicInfo.xml", .Latin1NoCase) == 0
        {
            let bytes = catch Archive.Zip.loadEntry(fileName, entry) { break }
            result.info = ComicInfo.read(cast(string, bytes.toSlice()))
            break
        }

        if identity == viewerFileIdentity(fileName)
        {
            result.fileIdentity = identity
        }

        return result
    }
}

// Shows one extracted image through the ordinary image viewer and keeps its temporary file owned.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    book:               Book
    load:               Viewer.BackgroundLoad!{Book}
    extract:            Archive.ZipEntryExtract
    late embedded:      Viewer.Embedded
    sourceFile:         String
    previewFile:        String
    services:           Viewer.HostServices
    failure:            Viewer.FailureDiagnostic
    pendingPage:        u64  = Swag.U64.Max
    activePage:         u64  = Swag.U64.Max
    rightToLeft:        bool
    resumeIdentity:     String
    resumePage:         u64
    resumeRightToLeft:  bool
    awaitingRetirement: bool
    retiring:           bool
    openingPage:        bool = true
    retryTimer:         maybe *Timer

    using steps: Viewer.PageSteps
    edges:       Viewer.PageEdges

    late
    {
        status:    *Label
        pageLabel: *IconButton
    }
}

// Returns the first picture shown under `wnd`, the page the embedded viewer presents.
private func shownPicture(wnd: *Wnd)->maybe *ImageView
{
    for child in wnd.children where child.isLocallyVisible()
    {
        if child is ImageView as picture
        {
            return picture
        }

        if let found = shownPicture(child)
        {
            return found
        }
    }

    return null
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.comic.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .extract.claim(evt)
        {
            .continuePage()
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

        let resume = .resumeIdentity.count and
                     .resumeIdentity == .book.fileIdentity and
                     .resumePage < .book.pages.count
        .rightToLeft    = resume ? .resumeRightToLeft : .book.info.rightToLeft
        .edges.mirrored = .rightToLeft

        .refreshNavigation()
        .showPage(resume ? .resumePage : 0)
        .resumeIdentity.clear()
        .services.loadingChanged(me)
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer != .retryTimer
        {
            evt.accepted = false
            return
        }

        .stopTimer(ref .retryTimer)
        .continuePage()
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if .handlePagingKey(evt)
        {
            return
        }

        if evt.kind != .Pressed or evt.modifiers != .None
        {
            evt.accepted = false
            return
        }

        switch evt.key
        {
        case .Left:  .steps.turn(.rightToLeft ? 1 : -1)
        case .Right: .steps.turn(.rightToLeft ? -1 : 1)
        default:     evt.accepted = false
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .previousButton.toolTip = appStrings().ui_PreviousPage
            .nextButton.toolTip     = appStrings().ui_NextPage
            .refreshNavigation()
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}

private impl Panel
{
    // Applied before the archive finishes loading, so reopening extracts the saved page first.
    internal mtd prepareResume(page: u64, rightToLeft: bool, fileIdentity: string)
    {
        .resumeIdentity    = fileIdentity
        .resumePage        = page
        .resumeRightToLeft = rightToLeft

        // A fast archive worker can finish before the host applies the saved reading state.
        if not .load.isPending() and .book.fileIdentity == fileIdentity and page < .book.pages.count
        {
            .rightToLeft    = rightToLeft
            .edges.mirrored = rightToLeft
            .showPage(page)
        }
    }

    mtd handlePagingKey(evt: *const KeyEvent)->bool
    {
        let direction = Viewer.pageKeyDirection(evt)
        if direction
        {
            .steps.turn(direction)
            return true
        }

        if evt.kind != .Pressed or evt.modifiers != .Control
        {
            return false
        }

        switch evt.key
        {
        case .Home: .sendCommandEvent("scope.comic.first")
        case .End:  .sendCommandEvent("scope.comic.last")
        default:    return false
        }

        return true
    }

    mtd refreshNavigation()
    {
        let page    = .pendingPage != Swag.U64.Max ? .pendingPage : .activePage
        let hasPage = page != Swag.U64.Max
        if .steps.updateSteps(page, .book.pages.count)
        {
            .services.chromeChanged(me)
        }

        if hasPage
        {
            .services.showDetails(me, texts().ui_Name)
        }
    }

    internal mtd turn(delta: s32)
    {
        let page = .pendingPage != Swag.U64.Max ? .pendingPage : .activePage
        if page == Swag.U64.Max
        {
            return
        }

        if delta < 0 and page > 0
        {
            .showPage(page - 1)
        }
        else if delta > 0 and page + 1 < .book.pages.count
        {
            .showPage(page + 1)
        }
    }

    mtd showBoundary(direction: s32)
    {
        if .steps.canTurn(direction)
        {
            .showPage(direction < 0 ? 0 : .book.pages.count - 1)
        }
    }

    internal mtd toggleReadingDirection()
    {
        .rightToLeft    = not .rightToLeft
        .edges.mirrored = .rightToLeft
    }

    // Returns the page picture as shown, in surface coordinates: the margins beside it turn the pages.
    internal mtd pageBounds()->Math.Rectangle
    {
        if let picture = shownPicture(me)
        {
            return picture.localToSurface(picture.contentRect())
        }

        return {}
    }

    mtd showPage(index: u64)
    {
        if index >= .book.pages.count or index == .pendingPage or index == .activePage
        {
            return
        }

        .pendingPage = index
        .status.setLocalizedText(func()->string => texts().ui_Preparing)
        .status.show()
        .status.bringToFront()
        .refreshNavigation()
        .continuePage()
    }

    mtd clearPreviewFile()
    {
        if .previewFile.isEmpty()
        {
            return
        }

        discard catch File.delete(.previewFile)
        .previewFile.clear()
        .activePage = Swag.U64.Max
    }

    // Retires an old embedded page before extracting a new one; task notifications drive each step.
    mtd continuePage()
    {
        if .retiring
        {
            return
        }

        if .extract.started
        {
            if not .extract.isDone()
            {
                return
            }

            let failure = .extract.finish()
            if not failure.isEmpty()
            {
                .previewFile.clear()
                .status.setText(failure)
                .services.failed(me, failure)
                return
            }

            if .pendingPage == Swag.U64.Max or .pendingPage == .activePage
            {
                let entry = ref .book.archive.entries[.book.pages[.activePage]]
                catch .embedded.open(.previewFile, entry.path) as e
                {
                    .services.failed(me, Viewer.failureText(e))
                    return
                }

                if let picture = shownPicture(me)
                {
                    picture.enableAreaFilteredFit()
                }

                .status.hide()
                .services.loadingChanged(me)
                return
            }
        }

        if .pendingPage == Swag.U64.Max
        {
            return
        }

        if not .retirePage()
        {
            .awaitingRetirement = true
            return
        }

        .clearPreviewFile()
        .activePage  = .pendingPage
        .pendingPage = Swag.U64.Max
        let entry     = ref .book.archive.entries[.book.pages[.activePage]]
        let extension = Path.lowercaseExtension(entry.path)
        var name      = Format.toString("swagscope-comic-%", Guid64.random())
        name         += extension
        .previewFile = Path.combine(Env.getSpecialDirectory(.Temp), name)
        .extract.start(.sourceFile, entry, .previewFile, me)
        .refreshNavigation()
    }

    mtd retryPreview()
    {
        if not .awaitingRetirement
        {
            return
        }

        .awaitingRetirement = false
        if not .retryTimer
        {
            .retryTimer = .addTimer(1_ms)
        }
    }

    mtd retirePage()->bool
    {
        if let picture = shownPicture(me)
        {
            if not picture.retireFilteredFit()
            {
                return false
            }
        }

        return .embedded.retire()
    }

    mtd retire()->bool
    {
        .retiring = true
        if not .load.retire() or not .extract.retire() or not .retirePage()
        {
            return false
        }

        .stopTimer(ref .retryTimer)
        .clearPreviewFile()
        return true
    }

    internal mtd isLoading()->bool
    {
        // A page asked for while the one before retires has not started its own work yet.
        let isWaiting = .awaitingRetirement or .retryTimer != null
        return isWaiting or .load.isPending() or .extract.started or .embedded.isLoading()
    }

    mtd needsLoadingOverlay()->bool
    {
        // The host checks whether it can reveal the reader before it polls ongoing work.
        if .openingPage and
           not .load.isPending() and
           (not .isLoading() or (shownPicture(me)?.hasPicture() orelse false))
        {
            .openingPage = false
        }

        return .openingPage
    }

    mtd loadingProgress()->Viewer.LoadingProgress
    {
        return {phase: .load.isPending() ? .IndexingDocument : .ReadingFirstPage}
    }

    mtd describeLens(entries: *Viewer.LensEntries)
    {
        .steps.addPageJump(entries)

        // `:` and a page number go to that page.
        if entries.prefix == .Line
        {
            let typed = Latin1.trim(entries.query.toString())
            let page  = catch StrConv.toU64(typed)
            {
                return
            }
            for c in typed where not Latin1.isDigit(c)
            {
                return
            }

            if not page or page > .book.pages.count
            {
                return
            }

            let entry = entries.addOptionInvocation("scope.comic.goToPage", "page", typed, Format.toString(appStrings().lens_GoToPage, page), .GoTo)
            if entry
            {
                entry.lead = Format.toString("%", page)
            }

            return
        }

        // A manga turns back with the right arrow, so the row teaches the arrow that turns its way.
        let back    = .rightToLeft ? Input.Key.Right : .Left
        let forward = .rightToLeft ? Input.Key.Left : .Right
        .steps.addPageTurn(entries, -1, texts().ui_Previous, shortcut: Input.formatKeyShortcut(.None, back))
        .steps.addPageTurn(entries, 1, texts().ui_Next, shortcut: Input.formatKeyShortcut(.None, forward))
        entries.add(texts().ui_First, .ChevronUp, func|view = me|() { view.showBoundary(-1) }, disabled: not .steps.canTurn(-1), defaultKey: {modifiers: .Control, key: .Home}, bindId: "scope.comic.first")
        entries.add(texts().ui_Last, .ChevronDown, func|view = me|() { view.showBoundary(1) }, disabled: not .steps.canTurn(1), defaultKey: {modifiers: .Control, key: .End}, bindId: "scope.comic.last")
        entries.add(texts().ui_RightToLeft, .Sort, func|view = me|() { view.toggleReadingDirection() }, checked: .rightToLeft, bindId: "scope.comic.rightToLeft")
    }

    // Describes the book in the information sheet: its pages, then what its `ComicInfo.xml` says.
    internal mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        if not .book.pages.count
        {
            return
        }

        var data: MediaInfoData
        data.addFigure(.Pages, .book.pages.count == 1 ? String.from(texts().ui_OnePage) : Format.toString(texts().ui_Pages, .book.pages.count))
        if not .book.info.isEmpty()
        {
            data.add(.Document, group: true)
            .book.info.describe(ref data)
        }

        data.describe(sheet)
    }

    func create(host: Viewer.Host)->*Panel
    {
        let services    = host.services()
        with let result = Wnd.create!{Panel}(host.contentParent(), "scope.comic")
        {
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .sourceFile      = host.fileName()
            .services        = services
        }

        let commands = host.createCommandGroup(Viewer.pageArrowsWidth(result.themeMetrics()))
        let readings = host.createInfoGroup(Viewer.PageReadoutWidth + 256)
        result.steps.bindCommands(result, "scope.comic.previous", "scope.comic.next", "scope.comic.goToPage")
        result.pageLabel = result.steps.createReading(commands, readings, "scope.comic.page", .Page, func|view = result|(dir) { view.turn(dir) }, func|view = result|(index) { view.showPage(index) })

        result.embedded = host.createEmbedded(result, readings)
        result.status   = Viewer.createLoadingLabel(result, texts().ui_Preparing)
        result.status.setLocalizedText(func()->string => texts().ui_Preparing)
        result.status.wndFlags |= .TopMost

        result.edges.attach(result, ref result.steps, func|view = result|()->Math.Rectangle => view.pageBounds())
        result.hookOnChildEvent = func|result|(_, evt)
        {
            if result.edges.claim(evt)
            {
                return true
            }

            if evt is KeyEvent as key where result.handlePagingKey(key)
            {
                return true
            }

            if evt is TaskEvent
            {
                result.retryPreview()
            }

            return false
        }

        result.refreshNavigation()
        result.load.start(host.fileName(), ref Book.load, result)
        result.applyLayout()
        return result
    }
}

// Creates the sequential comic-book reader.
func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })
    with var lifecycle: Viewer.LifecycleApi
    {
        .isLoading           = func|view|()->bool => view.isLoading()
        .needsLoadingOverlay = func|view|()->bool => view.needsLoadingOverlay()
        .readLoadingProgress = func|view|()->Viewer.LoadingProgress => view.loadingProgress()
        .retire              = func|view|()->bool => view.retire()
    }

    host.setLifecycle(lifecycle)
}
