#global internal
#global namespace Viewers.Archive

using Core, Gui, Swagscope.Viewers.Binary

private const TreeWidth = 380.0

// Orders archive tree rows with directories before files at every level, then by natural name.
//
// Directory rows carry no entry payload, including empty explicit directories.
func compareTreeLines(a, b: maybe *ListLine, column: u32, descending: bool)->s32
{
    if not a or not b
    {
        return 0
    }

    let aFolder = a.userData0 == null
    let bFolder = b.userData0 == null
    if aFolder != bFolder
    {
        return aFolder ? -1 : 1
    }

    let sortColumn = column < a.items.count and column < b.items.count ? column : 0
    let aItem      = a.itemAt(sortColumn)
    let bItem      = b.itemAt(sortColumn)
    let aText      = aItem.sortKey.isEmpty() ? ref aItem.name.text : ref aItem.sortKey
    let bText      = bItem.sortKey.isEmpty() ? ref bItem.name.text : ref bItem.sortKey
    var result     = Text.compareNames(deref aText, deref bText)
    if descending
    {
        result *= -1
    }

    return result
}

// Reports whether the content is a ZIP container, whatever the format built on it is called.
//
// An archive opens either on the header of its first entry or, when it holds nothing at all, on
// its end record.
private func pluginProbe(content: Viewer.ProbeContent)->bool
{
    if content.head.count >= 2 and content.head[0] == 0x1F and content.head[1] == 0x8B
    {
        return true
    }

    if content.head.count >= 262 and
       content.head[257] == 'u' and
       content.head[258] == 's' and
       content.head[259] == 't' and
       content.head[260] == 'a' and
       content.head[261] == 'r'
    {
        return true
    }

    if content.startsWith("BZh") or
       content.startsWith("7z") or
       content.startsWith("Rar!") or
       content.startsWith("MSCF") or
       content.startsWith("07070")
    {
        return true
    }

    if content.head.count >= 6 and
       content.head[0] == 0xFD and
       content.head[1] == 0x37 and
       content.head[2] == 0x7A and
       content.head[3] == 0x58 and
       content.head[4] == 0x5A and
       content.head[5] == 0
    {
        return true
    }

    if not content.startsWith("PK") or content.head.count < 4
    {
        return false
    }

    return (content.head[2] == 3 and content.head[3] == 4) or (content.head[2] == 5 and content.head[3] == 6)
}

// Describes the archive viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key         = "archive"
        .staticName  = "Archive"
        .resolveName = func()->string => texts().ui_Name
        .attach      = ref registerTexts
        .iconAtlas   = viewerIcons()
        .iconIndex   = cast(s32, ViewerIcons.Archive)
        .create      = ref createViewer

        // Interactive archives use Explorer. The thumbnail fallback owns one reading line
        // for either its listing or the open entry, never both at once.
        .showReadingLine = false
        .probe           = ref pluginProbe
        .smokeFixture    = "zip/archive.zip"
        .addSelectors(".zip;.tar;.gz;.tgz;.tar.gz;.tar.zst;.tzst;.tar.bz2;.tbz2;.tbz;.tar.xz;.txz;.bz2;.xz;.7z;.rar;.cab;.iso;.cpio;.zst;.deb;.jar;.war;.apk;.aar;.epub;.cbz;.cbr;.whl;.nupkg;.vsix;.crx;.xpi;.docx;.docm;.dotx;.dotm;.xlsx;.xlsm;.xltx;.xltm;.pptx;.odt;.ods;.odp;.odg;.fodg;.ott;.ots;.otp;.otg")
    }

    return result
}

// Prepares one archive preview away from the GUI thread.
struct ZipEntryExtract
{
    using operation: Viewer.BackgroundOperation
    archiveFileName: String
    entry:           ZipEntry
    destination:     String
    budget:          PreviewBudget
    pool:            maybe *PreviewPool
    error:           String
    linkTarget:      String
    prepared:        String
}

impl ZipEntryExtract
{
    // Prepares `entry` on the worker task. A regular file is extracted to `destination`, while
    // a link supplies only metadata. `owner` receives a [[Gui.TaskEvent]] when it ends.
    mtd start(archiveFileName: string,
              entry: *const ZipEntry,
              destination: string,
              owner: maybe *Wnd = null,
              budget: PreviewBudget = {},
              pool: maybe *PreviewPool = null)
        where .entry.path keeps entry
        where .owner keeps owner
        where .pool keeps pool
        where .task keeps owner
    {
        Swag.assert(not .started)
        .archiveFileName = archiveFileName
        .entry           = deref entry
        .destination     = destination
        .budget          = budget
        .pool            = pool
        .error.clear()
        .linkTarget.clear()
        .prepared.clear()

        let operation = me
        .submit(func|operation|()
        {
            catch
            {
                if operation.entry.isLink()
                {
                    operation.linkTarget = try Zip.loadLinkTarget(operation.archiveFileName, ref operation.entry)
                }
                else if not operation.destination.isEmpty()
                {
                    operation.budget = try operation.budget.extractEntry(operation.archiveFileName,
                                                                         ref operation.entry,
                                                                         operation.destination,
                                                                         pool: operation.pool)
                }
                else if let pool = operation.pool
                {
                    operation.prepared = try operation.budget.openEntry(operation.archiveFileName, ref operation.entry, pool)
                }
                else
                {
                    fail Errors.BadParameterError{}
                }
            } as e
            {
                operation.error = previewFailureText(e)
            }
        },
                owner)
    }

    mtd finish()->String
    {
        Swag.assert(.isDone())
        .wait()
        return #move .error
    }

    mtd retire()->bool
    {
        if not .started
        {
            return true
        }

        if not .isDone()
        {
            return false
        }

        .wait()
        .pool?.remove(.prepared)
        .prepared.clear()
        return true
    }

    mtd opDrop()
    {
        .wait()
        .pool?.remove(.prepared)
    }
}

// Shows the entries of a ZIP archive, then the opened entry in the same content area.
//
// The preview opens the extracted entry through the ordinary viewer registry.
#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    late
    {
        splitter:      *SplitterCtrl
        treePane:      *Wnd
        list:          *ListCtrl
        previewPane:   *Wnd
        backButton:    *IconButton
        returnBar:     *Wnd
        entryName:     *Label
        facts:         *Label
        previewStatus: *Label
        previewPool:   *PreviewPool
    }

    late embedded:      Viewer.Embedded
    archive:            Zip
    entryLines:         Array!{maybe *ListLine}
    load:               Viewer.BackgroundLoad!{Zip}
    extract:            ZipEntryExtract
    budget:             PreviewBudget
    previewTimer:       maybe *Timer
    pendingPreview:     u64 = Swag.U64.Max
    sortColumn:         u32
    descending:         bool
    awaitingRetirement: bool     // The previous preview is still retiring; the next task event below the panel asks again.
    retiring:           bool
    returningToEntries: bool
    activePreview:      u64 = Swag.U64.Max
    previewFile:        String
    sourceFile:         String
    services:           Viewer.HostServices
    failureReason:      Viewer.FailureDiagnostic
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.archive.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .extract.task.cancel()
        .extract.wait()
        .clearPreviewFile()
    }

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if .extract.claim(evt)
        {
            .continuePreview()
            return
        }

        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        .failureReason = .load.finishDiagnostic(ref .archive)
        if .failureReason.kind != .None
        {
            .services.failed(me, ref .failureReason)
            return
        }

        .publishArchive()
        .services.loadingChanged(me)
    }

    mtd impl onTimerEvent(evt: *TimerEvent)
    {
        if evt.timer == .previewTimer
        {
            .stopTimer(ref .previewTimer)
            .continuePreview()
            return
        }

        evt.accepted = false
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
            if not .archive.entries.isEmpty()
            {
                .publishArchiveDetails()
            }
        }

        .wnd.IWnd.onNotifyEvent(evt)
    }
}

private impl Panel
{
    mtd publishArchiveDetails()
    {
        let count   = .archive.entries.count
        let entries = count == 1 ? String.from(texts().ui_OneEntry) : Format.toString(texts().ui_Entries, count)
        let text    = Format.toString(texts().ui_Details,
                                      entries,
                                      displaySize(.archive.uncompressedSize),
                                      displaySize(.archive.compressedSize))
        .facts.setText(text)
        .facts.toolTip = text
        .services.showDetails(me, text)
    }

    // Returns the line glyph of the kind of `path`: in the hue of its kind, or the soft ink of a
    // listing for a kind without one.
    mtd lineGlyph(path: string, isDirectory: bool)->Icon
    {
        var result = .theme().fileGlyph(path, isDirectory, themeRowIconSize(.themeMetrics()))
        if result.color.a == 0
        {
            result.color = .themeColors().softText
        }

        return result
    }

    mtd fileIcon(entry: *const ZipEntry)->Icon
    {
        return entry.isLink() ? .theme().icon(.Link, themeRowIconSize(.themeMetrics())) :
               .lineGlyph(entry.path, entry.isDirectory)
    }

    // Fills the entry tree from the archive listing, creating each folder once even when the
    // archive records only the files inside it, then expands the top-level folders and sorts by
    // name.
    mtd publishArchive()
    {
        .list.clear()
        .entryLines.clear()
        .entryLines.resize(.archive.entries.count)

        var folders: HashTable!{String, *ListLine}
        for ref entry, entryIndex in .archive.entries
        {
            let parts = Tokenize.split(entry.path, '/'_rune)
            var prefix: String
            var parent: maybe *ListLine
            for part, partIndex in parts where part.count
            {
                if not prefix.isEmpty()
                {
                    prefix += '/'_u8
                }

                prefix += part
                let isLeaf = partIndex + 1 == parts.count
                if not isLeaf or entry.isDirectory
                {
                    let found = folders.tryFind(prefix)
                    if found
                    {
                        parent = found.value
                        continue
                    }

                    let line = .list.createLine(part, .lineGlyph(prefix, true), parent)
                    folders.add(prefix, line)
                    parent = line
                    if isLeaf
                    {
                        .entryLines[entryIndex] = line
                    }

                    continue
                }

                let line = .list.createLine(parent)
                line.setItem(0, part, .fileIcon(entry))
                let size = line.setItem(1, displaySize(entry.uncompressedSize))
                size.sortKey   = Format.toString("%{X016}", entry.uncompressedSize)
                line.userData0 = cast(maybe *void, entryIndex + 1)
                .entryLines[entryIndex] = line
            }
        }

        var roots: Array!{*ListLine}
        let rootCount = .list.lineCount()
        for index in rootCount
        {
            let line = .list.lineAt(index)
            if line!.canExpand()
            {
                roots.add(line)
            }
        }

        for line in roots
        {
            .list.expand(line)
        }

        .list.sort(0, persistent: true)
        .list.computeLayout()
        if .archive.entries.isEmpty()
        {
            .showPreviewStatus(texts().ui_Empty)
        }
        else
        {
            .showPreviewStatus(texts().ui_Select)
        }

        .publishArchiveDetails()
    }

    mtd selectedEntryIndex()->u64
    {
        let line = .list.selectedLine()
        if not line or not line.userData0
        {
            return Swag.U64.Max
        }

        return cast(u64, line.userData0) - 1
    }

    mtd previewSelectedEntry()
    {
        let index = .selectedEntryIndex()
        if index != Swag.U64.Max
        {
            .requestPreview(index)
        }
    }

    internal mtd requestPreview(index: u64)
    {
        if index >= .archive.entries.count or .archive.entries[index].isDirectory
        {
            return
        }

        .splitter.setPaneVisible(0, false)
        .splitter.setPaneVisible(1, true)
        .splitter.applyLayout()
        .backButton.enable(true)
        .facts.hide()
        .entryName.setText(.archive.entries[index].path)
        .returnBar.show()
        .applyLayout()
        let entry = ref .archive.entries[index]
        if entry.isDebian
        {
            let labels = texts()
            .showPreviewStatus(Format.toString("%  %\n%  [%, %)\n%", labels.ui_DebianVersion, .archive.debianVersion, labels.ui_SourceRange, entry.dataOffset, entry.dataOffset + entry.uncompressedSize, labels.ui_DebianReadOnly))
            return
        }

        if not .returningToEntries and (index == .pendingPreview or index == .activePreview)
        {
            return
        }

        .returningToEntries = false
        .pendingPreview     = index
        .showPreviewStatus(texts().ui_Previewing)
        .continuePreview()
    }

    // Asks the previous preview again, now that a task below the panel has ended. The event that
    // says so is still on its way to a window the answer may destroy, so the question waits for
    // the next turn of the event loop.
    mtd retryPreview()
    {
        if not .awaitingRetirement
        {
            return
        }

        .awaitingRetirement = false
        if not .previewTimer
        {
            .previewTimer = .addTimer(1_ms)
        }
    }

    mtd clearPreviewFile()
    {
        if not .previewFile.isEmpty()
        {
            .previewPool.remove(.previewFile)
            .previewFile.clear()
        }

        .activePreview = Swag.U64.Max
    }

    // Advances the preview: opens the extracted entry once its extraction finishes, then retires the
    // previous embedded viewer and extracts the next pending entry to a temporary file. A newer
    // selection supersedes the extraction in flight.
    //
    // Nothing polls. The extraction ends with a task event to this panel, and a previous viewer
    // that is still retiring ends its work with a task event below it.
    mtd continuePreview()
    {
        if .retiring
        {
            return
        }

        if .returningToEntries
        {
            if not .extract.retire()
            {
                return
            }

            if not .embedded.retire()
            {
                .awaitingRetirement = true
                return
            }

            .clearPreviewFile()
            .returningToEntries = false
            return
        }

        if .extract.started
        {
            if not .extract.isDone()
            {
                return
            }

            let error = .extract.finish()
            .previewFile = #move .extract.prepared
            if not error.isEmpty()
            {
                // Failed extraction never transfers ownership of the destination file.
                .previewFile.clear()
                .activePreview = Swag.U64.Max
                if .pendingPreview == Swag.U64.Max
                {
                    .showPreviewStatus(Format.toString("%\n%", texts().ui_PreviewError, error))
                    return
                }
            }
            else if .pendingPreview != Swag.U64.Max and .pendingPreview != .activePreview
            {
                .clearPreviewFile()
            }
            else
            {
                let entry = ref .archive.entries[.activePreview]
                if entry.isLink()
                {
                    .showLinkTarget()
                    return
                }

                catch .embedded.open(.previewFile, entry.path) as e
                {
                    .showPreviewStatus(Format.toString("%\n%", texts().ui_PreviewError, Viewer.failureText(e)))
                    return
                }

                .previewStatus.hide()
            }
        }

        if .pendingPreview == Swag.U64.Max
        {
            return
        }

        if not .embedded.retire()
        {
            .awaitingRetirement = true
            return
        }

        .clearPreviewFile()
        let index = .pendingPreview
        .pendingPreview = Swag.U64.Max
        .activePreview  = index
        let entry = ref .archive.entries[index]
        if entry.isLink()
        {
            .extract.start(.sourceFile, entry, "", me)
            return
        }

        .extract.start(.sourceFile, entry, "", me, budget: .budget, pool: .previewPool)
    }

    mtd showLinkTarget()
    {
        let strings = texts()
        .showPreviewStatus(Format.toString("%\n\n%\n%\n\n%",
                                           linkKindText(.archive.entries[.activePreview].linkKind),
                                           strings.ui_LinkTarget,
                                           linkTargetText(.extract.linkTarget),
                                           strings.ui_LinkCapabilities))
    }

    mtd showPreviewStatus(text: string)
    {
        .previewStatus.setText(text)
        .previewStatus.show()
        .previewStatus.bringToFront()
    }

    // Selects the entry line of `match`, expanding the folders above it. Returns false when the
    // entry has no line in the tree.
    internal mtd revealMatch(match: Viewer.SearchMatch, _: string)->bool
    {
        if match.major >= .entryLines.count
        {
            return false
        }

        let line = .entryLines[match.major]
        if not line
        {
            return false
        }

        var chain: Array!{*ListLine}
        var parent = line.parent
        while parent
        {
            chain.add(parent)
            parent = parent.parent
        }

        for folder in chain.reversed()
        {
            .list.expand(folder)
        }

        for index in .list.lineCount() where .list.lineAt(index) == line
        {
            .list.unselectAll()
            .list.selectLine(index)
            .list.setFocusedIndex(index)
            return true
        }

        return false
    }

    // Reports the bounds of the focused match, marked on the entry name its row shows.
    //
    // A query matches an entry's whole path, and what the reader can see of that path is the
    // name in the tree.
    internal mtd searchBounds(result: *Math.Rectangle)->bool
    {
        if .list.focusIndex >= .list.lineCount()
        {
            return false
        }

        let line = .list.lineAt(.list.focusIndex)
        if not line or line.items.isEmpty()
        {
            return false
        }

        let name = line.items[0]!.name.text.toString()
        return Viewer.listCellMatchBounds(.list, .list.focusIndex, 0, name, 0, name.count, result)
    }

    internal mtd collectMatches(text: string, options: Viewer.SearchOptions, result: *Array!{Viewer.SearchMatch})
        where ends result
    {
        var matcher = catch Viewer.createNameMatcher(text, options)
        {
            return
        }
        for ref entry, index in .archive.entries
        {
            Viewer.collectTextMatches(entry.path, ref matcher, index, 0, 0, result)
        }
    }

    internal mtd clearSearch()
    {
        .list.unselectAll()
    }

    mtd describeSearch(result: *Viewer.SearchPresentation)
    {
        result.placeholder = texts().ui_SearchPlaceholder
        result.canFilter   = false
    }

    mtd retranslate()
    {
        .list.header.itemAt(0).name = texts().ui_ColName
        .list.header.itemAt(1).name = texts().ui_ColSize
        .list.header.invalidate()
        if .extract.started
        {
            return
        }

        if .activePreview == Swag.U64.Max
        {
            .showPreviewStatus(.archive.entries.isEmpty() and not .load.isPending() ? texts().ui_Empty : texts().ui_Select)
        }
        else if .archive.entries[.activePreview].isLink()
        {
            .showLinkTarget()
        }
    }

    mtd retire()->bool
    {
        .retiring = true
        if not .load.retire() or not .extract.retire() or not .embedded.retire()
        {
            return false
        }

        .stopTimer(ref .previewTimer)

        .clearPreviewFile()
        return true
    }

    mtd describeLens(entries: *Viewer.LensEntries)
    {
        entries.add(appStrings().cmd_ReturnToExplorer, .ChevronLeft, func|view = me|() { view.returnToEntries() }, disabled: not .backButton.isEnabled(), bindId: "scope.archive.returnToEntries")
        entries.add(appStrings().cmd_OpenChosen,
                    .OpenFile,
                    func|view = me|() { view.previewSelectedEntry() },
                    disabled: .selectedEntryIndex() == Swag.U64.Max,
                    bindId: "scope.archive.previewEntry")
        entries.addArgumentCommand("scope.archive.sortColumn",
                                   appStrings().cmd_SortAscending,
                                   .Sort,
                                   func|view = me|(args)
                                   {
                                       let sort = Viewer.sortColumnArguments(args, 2, view.sortColumn, view.descending)
                                       if sort.column < 2
                                       {
                                           view.sortEntries(sort.column, sort.descending)
                                       }
                                   },
                                   list: false,
                                   argumentHelp: "Use column: with a one-based column number. Use descending: true or descending: false to specify the direction.",
                                   argumentType: Viewer.SortOptions)

        if entries.prefix == .Action or entries.query.count
        {
            Viewer.describeColumnSort(entries, "scope.archive.sortColumn", texts().ui_ColName, 0, .sortColumn == 0, .descending)
            Viewer.describeColumnSort(entries, "scope.archive.sortColumn", texts().ui_ColSize, 1, .sortColumn == 1, .descending)
        }
    }

    mtd sortEntries(column: u32, descending: bool)
    {
        .descending = descending
        .sortColumn = column
        .list.sort(column, descending, persistent: true)
        .list.header.setSortIndicator(column, descending ? .Descending : .Ascending)
    }

    mtd returnToEntries()
    {
        .splitter.setPaneVisible(1, false)
        .splitter.setPaneVisible(0, true)
        .splitter.applyLayout()
        .backButton.enable(false)
        .returnBar.hide()
        .facts.show()
        .applyLayout()
        .list.setFocus()
        .pendingPreview     = Swag.U64.Max
        .returningToEntries = true
        .continuePreview()
    }

    // Builds the archive panel: a splitter holding the entry tree and the preview pane. Loads the
    // archive listing in the background.
    func create(host: Viewer.Host)->*Panel
    {
        let parent      = host.contentParent()
        let window      = viewerWindowFor(parent)
        with let result = Wnd.create!{Panel}(parent, "scope.archive")
        {
            .backgroundStyle = .View
            .sourceFile      = host.fileName()
            .services        = host.services()
            .previewPool     = ref window.archivePreviews
        }

        if let archive = parent.ancestorByType!{Panel}()
        {
            result.budget = archive.extract.budget
        }
        else if let embedded = parent.ancestorByType!{EmbeddedViewer}()
        {
            result.budget = embedded.archiveBudget
        }
        else
        {
            result.budget = window.explorer?.archiveBudgetFor(host.fileName()) orelse {}
        }

        with result.facts = Label.create(result, "", {0, 0, 0, ViewerReadingLine.Height}, null, .Ellipsis | .SecondaryText)
        {
            .dockStyle = .Bottom
            .margin    = {result.themeMetrics().floating_Inset, 0, result.themeMetrics().floating_Inset, 4}
            .style.addStyleSheetColors("label_TextLight $label_TextFaint")
            .style.setFont(result.theme().createDefaultFontFs(12), .Regular)
            .setTextAlignment(.Left, .OpticalCenter)
        }

        result.splitter = SplitterCtrl.create(result)
        result.splitter.dockStyle = .Center
        result.createEntryTree()
        result.createPreviewPane(host)

        with let treeItem = result.splitter.addPane(result.treePane, TreeWidth)
        {
            .size         = TreeWidth
            .minimumSize  = 260
            .preserveSize = true
        }

        result.splitter.addPane(result.previewPane).minimumSize = 0
        result.splitter.setPaneVisible(1, false)
        result.splitter.flags = .HideDividers
        with result.returnBar = Wnd.create!{Wnd}(result, {0, 0, 0, 36})
        {
            .dockStyle       = .Top
            .backgroundStyle = .Transparent
            .hide()
        }

        result.returnBar.sendToBack()
        with result.backButton = Viewer.createActionButton(result.returnBar, .ChevronLeft)
        {
            .dockStyle = .Left
            .toolTip   = appStrings().cmd_ReturnToExplorer
            .enable(false)
            .sigPressed += func|result|(_) { result.sendCommandEvent("scope.archive.returnToEntries") }
        }

        with result.entryName = Label.create(result.returnBar, "", {}, null, .Ellipsis | .SecondaryText)
        {
            .dockStyle = .Center
            .style.setFont(result.theme().createDefaultFontFs(12), .Regular)
            .setTextAlignment(.Left, .OpticalCenter)
        }

        result.hookOnChildEvent = func|viewer = result|(_, evt)
        {
            if evt is TaskEvent
            {
                viewer.retryPreview()
            }

            return false
        }

        result.load.start(host.fileName(), ref Zip.load, result)
        result.applyLayout()
        return result
    }

    // Creates the entry tree. Double-click or Enter opens a file; selection only selects it.
    mtd createEntryTree()
    {
        with .treePane = Wnd.create!{Wnd}(me.splitter)
        {
            .backgroundStyle = .Transparent
            .padding         = {8, 8, 8, 8}
        }

        with .list = ListCtrl.createMultiColumns(me.treePane)
        {
            .dockStyle    = .Center
            .compareLines = ref compareTreeLines
            .setSelectionMode(.Single)
            .setIconSize(themeRowIconSize(me.themeMetrics()))
            .updateFlags(.HotTrack | .Ellipsis)
            .scrollWnd.updateFlags(.DisableHorizontal)
            .header.form = .Transparent
            .addColumn(texts().ui_ColName, 170)
            .addColumn(texts().ui_ColSize, 60)
            .header.show(true)
            .header.setSortIndicator(0, .Ascending)
            .header.sigColumnClicked += func|viewer = me|(_, column)
            {
                viewer.sendCommand!{Viewer.SortOptions}("scope.archive.sortColumn", {column: cast(u64, column) + 1})
            }

            .sigLeftDoubleClicked += func|viewer = me|(_, _)
            {
                viewer.sendCommandEvent("scope.archive.previewEntry")
            }

            .sigKeyPressed += func|viewer = me|(_, event)
            {
                if event.key == .Enter and event.modifiers == .None
                {
                    viewer.sendCommandEvent("scope.archive.previewEntry")
                    event.accepted = true
                }
            }
        }
    }

    // Creates the preview pane, which hosts the embedded viewer under a status label.
    mtd createPreviewPane(host: Viewer.Host)
    {
        with .previewPane = Wnd.create!{Wnd}(me.splitter)
        {
            .backgroundStyle = .View
        }

        .embedded = host.createEmbedded(.previewPane)
        with .previewStatus = Label.create(me.previewPane, texts().ui_Select, {}, null, .WordWrap)
        {
            .dockStyle       = .Center
            .wndFlags        |= .TopMost
            .backgroundStyle = .View
            .padding         = {48, 48, 48, 48}
            .setTextAlignment(.Center, .Center)
        }
    }
}

// Creates the integrated archive viewer and connects its search and lifecycle to the host.
func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host)
    host.attachView(view)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })

    var search = Viewer.searchApi(view)
    search.describe = func|view|(presentation) => view.describeSearch(presentation)
    host.setSearch(search)

    with var lifecycle: Viewer.LifecycleApi
    {
        .isLoading = func|view|()->bool => view.load.isPending() or view.extract.started or view.embedded.isLoading()
        .needsLoadingOverlay = func|view|()->bool => view.load.isPending()
        .retire    = func|view|()->bool => view.retire()
    }

    host.setLifecycle(lifecycle)
}
