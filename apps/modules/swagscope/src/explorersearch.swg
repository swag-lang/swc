#global internal

using Core, Gui

enum ExplorerSkipReason { Unreadable, Link, Mount, Hidden }

const ExplorerSkipReasonValues: [4] ExplorerSkipReason = [.Unreadable, .Link, .Mount, .Hidden]

// One location the traversal met and did not list.
struct ExplorerSkippedPlace
{
    path:   String
    reason: ExplorerSkipReason
}

// What the traversal has read so far. `skipped` counts every place, including those the list no
// longer names.
struct ExplorerSearchProgress
{
    scanned: u64
    matches: u64
    skipped: u64
    limited: bool
    regex:   ViewerRegexSearchStatus
}

// Reports whether a listing leaves `name` out until hidden items are asked for.
func explorerHiddenName(name: string, attributes: u64)->bool =>
    (name.count != 0 and name[0] == '.') or cast(File.FileAttributes, attributes).has(.Hidden)

// Walks the folders below one location on a worker, nearest first, and hands its matches over in
// batches.
//
// A link to a folder is matched by its name and never entered, so a cycle cannot form. Another
// volume mounted below the root is not entered either: it may be remote, virtual or private. Both
// stay listed among the skipped places, with the folders that could not be read.
struct ExplorerTraversal
{
    // Bounds of one search. The matches live in the listing and the skipped places in a sheet.
    const MaxMatches = 10_000_u64
    const MaxScanned = 2_000_000_u64
    const MaxSkipped = 200_u64

    using operation: Viewer.BackgroundOperation
    root:            String
    query:           String
    options:         Viewer.SearchOptions
    hiddenItems:     bool
    maxMatches:      u64 = MaxMatches

    private
    {
        lock:     Swag.Mutex
        progress: ExplorerSearchProgress
        found:    Array!{ExplorerEntry}
        skipped:  Array!{ExplorerSkippedPlace}
    }
}

impl ExplorerTraversal
{
    mtd start(owner: maybe *Wnd = null)
        where .owner keeps owner
        where .task keeps owner
        where ends .found
        where ends .skipped
    {
        .progress = {}
        .found.clear()
        .skipped.clear()
        let traversal = me
        .submit(func|traversal|() { traversal.walk() }, owner)
    }

    // Reports whether the traversal answers this very question.
    mtd const asks(root, query: string, options: Viewer.SearchOptions, hiddenItems: bool)->bool =>
        .root == root and
        .query == query and
        .options.matchCase == options.matchCase and
        .options.wholeWord == options.wholeWord and
        .options.regularExpression == options.regularExpression and
        .hiddenItems == hiddenItems

    // Moves the matches found since the last call out of the worker, with the current readings.
    mtd take(found: *Array!{ExplorerEntry}, skipped: *Array!{ExplorerSkippedPlace})->ExplorerSearchProgress
        where found keeps me
        where skipped keeps me
    {
        Sync.scopedLock(ref .lock)
        deref found   = #move .found
        deref skipped = .skipped
        return .progress
    }

    private mtd skip(path: string, reason: ExplorerSkipReason)
    {
        Sync.scopedLock(ref .lock)
        .progress.skipped += 1
        if .skipped.count < MaxSkipped
        {
            .skipped.add({path: path, reason: reason})
        }
    }

    private mtd hand(batch: *Array!{ExplorerEntry}, scanned: u64)
    {
        Sync.scopedLock(ref .lock)
        .progress.scanned = scanned
        .progress.matches += batch.count
        for ref entry in deref batch
        {
            .found.add(#move deref entry)
        }

        batch.clear()
    }

    private mtd stopAtLimit()
    {
        Sync.scopedLock(ref .lock)
        .progress.limited = true
    }

    private mtd stopOnPattern(status: ViewerRegexSearchStatus)
    {
        Sync.scopedLock(ref .lock)
        .progress.regex = status
    }

    private mtd walk()
    {
        const BatchSize = 256_u64

        let criteria = parseExplorerFilterCriteria(.query)
        if not criteria.valid
        {
            return
        }

        let name = criteria.name.toString()
        var subject: String     // The name the pattern reads, which must outlive its folder.
        var regex:   ViewerRegexSearch
        var literal: Text.NameFilter
        if name.count and .options.regularExpression
        {
            regex.prepare(name, .options)
            if regex.status != .Complete
            {
                .stopOnPattern(regex.status)
                return
            }
        }
        else if name.count
        {
            literal = assume Viewer.createNameFilter(name, .options, wildcards: true)
        }

        // A file fact says nothing about a folder: only its name can answer.
        let folders = not criteria.hasFileFacts()
        let mounts  = mountedFolders()
        let budget  = regex.budget

        // Nearest folders first, so the first rows are the ones closest to where the search began.
        var queue: Array!{String}
        var batch: Array!{ExplorerEntry}
        var scanned, matches: u64
        queue.add(.root)
        for var next = 0_u64; next < queue.count; next += 1
        {
            let folder = #move queue[next]
            var files  = catch Directory.enumerate(folder, {})
            {
                .skip(folder, .Unreadable)
                continue
            }

            // The order of a directory is the file system's: a stopped search still lists by name.
            files.sort(func(a, b)->s32 => Text.compareNames(a.fullName, b.fullName))
            for ref file in files where not explorerTemporaryPeer(file.fullName)
            {
                if Swag.isCancelled()
                {
                    return
                }

                if scanned == MaxScanned
                {
                    .hand(ref batch, scanned)
                    .stopAtLimit()
                    return
                }

                scanned += 1
                let fileName = Path.fileName(file.fullName) orelse file.fullName.toString()
                let hidden   = not .hiddenItems and explorerHiddenName(fileName, cast(u64, file.attributes))
                if file.isDirectory()
                {
                    var path = file.fullName
                    Path.normalize(ref path)
                    switch
                    {
                    case hidden: .skip(path, .Hidden)
                    case file.attributes.has(.ReparsePoint): .skip(path, .Link)
                    case mounts.contains(path): .skip(path, .Mount)
                    default:     queue.add(#move path)
                    }
                }

                if hidden or (file.isDirectory() and not folders)
                {
                    continue
                }

                if name.count and .options.regularExpression
                {
                    // Each name has the whole budget: a deep tree must not exhaust a sound pattern.
                    regex.budget = budget
                    subject      = fileName
                    let matched = regex.nextMatch(subject).found
                    if regex.status != .Complete
                    {
                        .stopOnPattern(regex.status)
                        return
                    }

                    if not matched
                    {
                        continue
                    }
                }
                else if name.count and not literal.isMatch(fileName)
                {
                    continue
                }

                var entry = explorerFileEntry(file)
                if not criteria.matches(ref entry)
                {
                    continue
                }

                entry.location = relativeFolder(.root, folder)
                batch.add(#move entry)
                matches += 1
                if matches == .maxMatches
                {
                    .hand(ref batch, scanned)
                    .stopAtLimit()
                    return
                }

                if batch.count == BatchSize
                {
                    .hand(ref batch, scanned)
                }
            }

            .hand(ref batch, scanned)
        }
    }

    // Returns the folders other volumes are mounted on. A mounted folder of Windows is a reparse
    // point already, and its drives have no parent to be met from.
    private func mountedFolders()->HashSet!{String}
    {
        var result: #returntype
        #static if #os == Swag.TargetOs.Linux
        {
            let mounts = catch Directory.drives() orelse {}
            for ref mount in mounts where mount.count > 1
            {
                result.add(String.from(mount.toString()[until mount.count - 1]))
            }
        }

        return result
    }
}

// Returns `folder` as written from `root`, or nothing for the root itself.
func relativeFolder(root, folder: string)->string
    where result from folder
{
    var start = root.count
    while start < folder.count and Path.isDirectorySeparator(folder[start])
    {
        start += 1
    }

    return start < folder.count ? folder[start to] : ""
}

// The recursive search of one Explorer: its scope, its worker, and the folder listing set aside
// while the results stand in its place.
struct ExplorerSearch
{
    const PollInterval: Time.Duration = 100_ms

    queried:        bool     // Whether the page had a query when it was last filled.
    below:          bool     // Whether a query looks below the folder instead of filtering its rows.
    active:         bool     // Whether the rows of the page are results.
    running:        bool
    stopped:        bool     // The reader ended the traversal before it had read everything.
    restart:        bool     // The question changed while the worker was finishing the previous one.
    stale:          bool     // The rows still answer the previous question.
    traversal:      ExplorerTraversal
    progress:       ExplorerSearchProgress
    skipped:        Array!{ExplorerSkippedPlace}
    timer:          maybe *Timer
    nextDrain:      u64
    listing:        Array!{ExplorerEntry}
    hasReturn:      bool     // `returnSelected` and `returnScroll` say where the folder was left.
    returnSelected: String
    returnScroll:   Math.Point
    resuming:       bool     // `resume` takes the reader back to a result once the traversal ends.
    resume:         ExplorerFolderState
    reveal:         String     // The item to choose once its folder is listed.
}

impl Explorer
{
    // Reports whether the page shows a folder of the file system, which is what can be walked.
    mtd const canSearchBelow()->bool =>
        not .showingPlaces() and
        not .treeMode and
        .listingMatchesRequest and
        not .listing.path.isEmpty() and
        not .listing.isArchive and
        not .listing.isFileStore

    mtd wantsSearchBelow()->bool => .search.below and .canSearchBelow() and .filter.text().count != 0

    mtd nameSearchOptions()->Viewer.SearchOptions =>
    {matchCase: .window.searchMatchCaseOption,
     wholeWord: .window.searchWholeWordOption,
     regularExpression: .window.searchRegexOption}

    // Remembers where the folder stands before a query replaces its rows.
    mtd noteQueryStart()
    {
        if .search.active or .search.hasReturn or not .listingMatchesRequest
        {
            return
        }

        let state = ExplorerFolderState.capture(me)
        .search.hasReturn      = true
        .search.returnSelected = state.selected
        .search.returnScroll   = state.scroll
    }

    // Answers the query in force: from the rows of the folder, or from a traversal below it.
    mtd applyQuery()
    {
        let queried = .filter.text().count != 0
        if queried and not .search.queried
        {
            .noteQueryStart()
        }

        .search.queried = queried
        if .wantsSearchBelow()
        {
            let current = .search.active and
                          not .search.restart and
                          .search.traversal.asks(.listing.path, .filter.text(), .nameSearchOptions(), .window.showHiddenItems)
            if current
            {
                .fill()
                return
            }

            let entering = not .search.active
            .beginSearch()
            if entering
            {
                .buildColumns()
                .updateSortIndicators()
                .applyMode(.resolvedMode())
            }
            else
            {
                .fill(preserveListSelection: true)
            }
        }
        else if .search.active
        {
            .endSearch()
        }
        else
        {
            .fill()
            if not queried
            {
                .search.hasReturn = false
            }
        }
    }

    // Chooses what the query looks through. `query` replaces the one in force when it is given.
    mtd setSearchBelow(below: bool, query: string = "")
    {
        .search.below = below
        if query.count and query != .filter.text()
        {
            .window.searchBox.setText(query, notify: false)
            .filter.setText(query)
        }
        else
        {
            .applyQuery()
        }

        .layoutTools()
    }

    // Sets the folder rows aside when they stand on the page, and starts the traversal.
    mtd beginSearch()
    {
        if .search.active
        {
            .search.stale = true
        }
        else
        {
            .retireRows()
            .search.listing = #move .entries
            .search.active  = true
            .search.stale   = false
            .forgetRows()
        }

        .search.resuming = false
        .search.running  = true
        .search.stopped  = false
        .search.progress = {}
        .search.skipped.clear()
        .search.nextDrain = 0
        if .search.traversal.started
        {
            .search.traversal.task.cancel()
            .search.restart = true
        }
        else
        {
            .startTraversal()
        }

        if not .search.timer
        {
            .search.timer = .addTimer(ExplorerSearch.PollInterval)
        }
    }

    private mtd startTraversal()
    {
        with .search.traversal
        {
            .root        = me.listing.path
            .query       = me.filter.text()
            .options     = me.nameSearchOptions()
            .hiddenItems = me.window.showHiddenItems
        }

        .search.restart = false
        .search.traversal.start(me)
    }

    // Ends the traversal and keeps what it found.
    mtd stopSearch()
    {
        if not .search.running
        {
            return
        }

        .search.traversal.task.cancel()
        .search.running = false
        .search.stopped = true
        if .search.restart
        {
            // What the replaced traversal still holds answers another query.
            .dropStaleRows()
            .search.restart = false
        }
        else
        {
            .drainSearch()
        }

        .stopTimer(ref .search.timer)
        .fill(preserveListSelection: true)
    }

    // Puts the folder back on the page, where the reader left it once the query is lifted.
    private mtd endSearch()
    {
        .retireRows()
        .dropSearch()
        .entries = #move .search.listing
        .forgetRows()
        .forgetLocationSort()
        .sortPublishedEntries()
        .buildColumns()
        .updateSortIndicators()
        .applyMode(.resolvedMode())
        if .search.hasReturn and .filter.text().count == 0
        {
            let state = ExplorerFolderState{selected: .search.returnSelected, scroll: .search.returnScroll}
            state.restorePosition(me)
            .search.hasReturn = false
        }

        .requestListingDetails()
        .requestPreview()
    }

    // The location only orders results: the rows of one folder all share it.
    mtd forgetLocationSort()
    {
        if .sortColumn == cast(u32, ExplorerColumn.Location)
        {
            .sortColumn = 0
            .descending = false
        }
    }

    // Forgets the results without touching the page: its rows are being replaced, or are leaving.
    mtd dropSearch()
        where ends .search.skipped
        where ends any Application
        where ends any Timer
    {
        .search.traversal.task.cancel()
        .search.active   = false
        .search.running  = false
        .search.stopped  = false
        .search.restart  = false
        .search.stale    = false
        .search.resuming = false
        .search.progress = {}
        .search.skipped.clear()
        .stopTimer(ref .search.timer)
    }

    // Releases what the rows on the page hold and the previews being made for them.
    private mtd retireRows()
    {
        .suspend()
        .generation      += 1
        .listingRevision += 1
        .pendingOpen     = Swag.U64.Max
        for index in .cached
        {
            .entries[index].attempted = false
        }

        .clearTextures()
    }

    private mtd forgetRows()
    {
        .sortOrder.clear()
        .shown.clear()
        .selected = Swag.U64.Max
        .selectedFiles.clear()
        .grid.selectionAnchor = Swag.U64.Max
        .folderSizeRevision   = Swag.U64.Max
    }

    // The results of the previous query stay on the page until the new one has an answer.
    private mtd dropStaleRows()
    {
        if not .search.stale
        {
            return
        }

        .retireRows()
        .entries.clear()
        .forgetRows()
        .search.stale = false
    }

    // Adds the matches found since the last call to the page. Their rows keep their identity, so a
    // choice made while the traversal runs survives the rows that arrive after it.
    private mtd drainSearch()
    {
        var found: Array!{ExplorerEntry}
        .search.progress = .search.traversal.take(ref found, ref .search.skipped)
        if found.count or not .search.running
        {
            .dropStaleRows()
        }

        if found.count
        {
            for ref entry in found
            {
                .entries.add(#move deref entry)
            }

            .sortPublishedEntries()
        }
    }

    mtd pollSearch()
    {
        let now = Time.monotonicMicroseconds()
        if .search.restart or now < .search.nextDrain
        {
            return
        }

        let before  = .entries.count
        let skipped = .search.progress.skipped
        .drainSearch()
        if .entries.count == before and .search.progress.skipped == skipped
        {
            return
        }

        // A long listing takes longer to order and draw: leave the page most of the time.
        .fill(preserveListSelection: true)
        .search.nextDrain = now + 4 * (Time.monotonicMicroseconds() - now)
    }

    // Collects a traversal that ended, or starts the one that replaced it.
    mtd finishTraversal()
    {
        .search.traversal.wait()
        if .search.restart
        {
            .startTraversal()
            return
        }

        if not .search.running
        {
            return
        }

        .search.running = false
        .drainSearch()
        .stopTimer(ref .search.timer)
        .fill(preserveListSelection: true)
        if .search.resuming and .selected == Swag.U64.Max
        {
            .search.resume.restorePosition(me)
        }

        .search.resuming = false
        .requestListingDetails()
        .requestPreview()
    }

    // Leaves the results for the folder holding `path`, with that item chosen in it.
    mtd showInItsFolder(path: string)
    {
        let folder = Path.directoryName(path) orelse ""
        if not folder.count
        {
            return
        }

        let reveal = String.from(path)
        if .search.active and Path.equals(folder, .listing.path)
        {
            .clearQuery()
            .revealPath(reveal)
            return
        }

        .navigate(folder)
        .setQuerySilently("")
        .kindFilter            = .All
        .additionalKindFilters = 0
        .search.below          = false
        .search.reveal         = reveal
        .layoutTools()
    }

    mtd revealPath(path: string)
    {
        for index, row in .shown where Path.equals(.entries[index].path, path)
        {
            .revealRow(row)
            return
        }
    }

    // Writes the query without answering it: its rows are about to be replaced.
    mtd setQuerySilently(query: string)
    {
        .filter.setText(query, notify: false)
        if .window.isExploring()
        {
            .window.searchBox.setText(query, notify: false)
        }
    }

    // Lifts every filter of the page: the query, its scope and the kinds of file.
    mtd clearFilters()
    {
        .kindFilter = .All
        .additionalKindFilters = 0
        .refreshQuietMenus()
        .clearQuery()
        .fill()
    }

    // Says on the foot how far the traversal went.
    mtd searchSummary()->String
    {
        let text  = appStrings()
        let count = .shown.count
        let found = count == 1 ? String.from(text.explore_OneMatch) : Format.toString(text.explore_Matches, count)
        switch
        {
        case .search.running: return Format.toString("% · %", text.explore_Searching, found)
        case .search.stopped: return Format.toString("% · %", text.explore_SearchStopped, found)
        case .search.progress.limited: return Format.toString("% · %", text.explore_SearchLimited, found)
        default: return found
        }
    }

    // Lists the places the traversal did not enter, by reason. Choosing one opens it.
    mtd describeSkippedPlaces(page: *OptionSheet.Page)
    {
        let text = appStrings()
        page.title = text.explore_SkippedPlaces
        for reason in ExplorerSkipReasonValues
        {
            var headed: bool
            for ref place, index in .search.skipped where place.reason == reason
            {
                if not headed
                {
                    page.addHeading(explorerSkipReasonText(reason))
                    headed = true
                }

                let relative = relativeFolder(.listing.path, place.path)
                page.addAction(relative.count ? relative : place.path.toString(),
                               func|view = me, index|() { view.openSkippedPlace(index) },
                               closesSheet: true,
                               icon: .theme().icon(.Folder, themeRowIconSize(.themeMetrics())))
            }
        }

        if .search.progress.skipped > .search.skipped.count
        {
            page.addHeading(Format.toString(text.explore_SkippedMore, .search.progress.skipped - .search.skipped.count))
        }
    }

    private mtd openSkippedPlace(index: u64)
    {
        if index < .search.skipped.count
        {
            let path = String.from(.search.skipped[index].path)
            .navigate(path)
        }
    }

    mtd showSkippedPlaces()
    {
        if .search.active and .search.progress.skipped
        {
            let sheet = OptionSheet.View.create(.skippedLink, func|view = me|(page) { view.describeSkippedPlaces(page) }, owner: me)
            sheet.doModal(.skippedLink, autoDestroy: true)
        }
    }
}

func explorerSkipReasonText(reason: ExplorerSkipReason)->string
{
    let text = appStrings()
    switch #complete reason
    {
    case .Unreadable: return text.explore_SkippedUnreadable
    case .Link:       return text.explore_SkippedLinks
    case .Mount:      return text.explore_SkippedMounts
    case .Hidden:     return text.explore_SkippedHidden
    }
}
