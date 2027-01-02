using Core, Core.Errors, Gui

// The commands of the main window.
//
// Direct controls, menus and the lens share command identities and state. Shortcuts are
// registered once so every route teaches the same gesture.
namespace ViewerCommands
{
    const Lens              = "scope.lens"
    const About             = "scope.about"
    const Quit              = "scope.quit"
    const Information       = "scope.information"
    const ComputeSha256     = "scope.information.computeSha256"
    const CancelSha256      = "scope.information.cancelSha256"
    const CopySha256        = "scope.information.copySha256"
    const Open              = "scope.open"
    const OpenSibling       = "scope.file.openSibling"
    const ChooseViewer      = "scope.viewer.choose"
    const RevealOffset      = "scope.viewer.revealOffset"
    const Explore           = "scope.explore"
    const ReturnToExplorer  = "scope.explore.return"
    const Close             = "scope.close"
    const Dismiss           = "scope.dismiss"
    const Reload            = "scope.reload"
    const Print             = "scope.print"
    const PreviousFile      = "scope.previousFile"
    const NextFile          = "scope.nextFile"
    const OpenLink          = "scope.file.openLink"
    const DocumentBack      = "scope.file.goBack"
    const DocumentForward   = "scope.file.goForward"
    const OpenDefault       = "scope.file.openDefault"
    const OpenWith          = "scope.file.openWith"
    const ExploreContents   = "scope.file.exploreContents"
    const ViewAs            = "scope.viewer.viewAs"
    const Locate            = "scope.file.locate"
    const CopyPath          = "scope.file.copyPath"
    const CopyName          = "scope.file.copyName"
    const CopyFileFacts     = "scope.file.copyFacts"
    const Forget            = "scope.file.forget"
    const SameKind          = "scope.sameKind"
    const ClearHistory      = "scope.clearHistory"
    const ViewerRecent      = "scope.viewer.recent.show"
    const OpenViewerRecent  = "scope.viewer.recent.reopen"
    const ClearViewerRecent = "scope.viewer.recent.clearRecent"
    const KeepViewerRecent  = "scope.viewer.recent.keep"
    const Find              = "scope.find"
    const GoToLine          = "scope.goToLine"
    const FindNext          = "scope.findNext"
    const FindPrevious      = "scope.findPrevious"
    const SearchResults     = "scope.search.results"
    const SearchMatch       = "scope.search.match"
    const SearchProjection  = "scope.search.projection"
    const SearchMode        = "scope.search.mode.search"
    const FilterMode        = "scope.search.mode.filter"
    const MatchCase         = "scope.search.matchCase"
    const WholeWord         = "scope.search.wholeWord"
    const RegularExpression = "scope.search.regularExpression"
    const FullScreen        = "scope.fullScreen"
    const Outline           = "scope.outline"
    const SidePanel         = "scope.sidePanel"
    const PlayOnce          = "scope.play.once"
    const PlayRepeat        = "scope.play.repeat"
    const PlayFolder        = "scope.play.folder"
    const PlayShuffle       = "scope.play.shuffle"
    const Back              = "scope.explore.back"
    const Forward           = "scope.explore.forward"
    const Up                = "scope.explore.up"
    const Refresh           = "scope.explore.refresh"
    const ClearCaches       = "scope.explore.clearCaches"
    const PinFolder         = "scope.explore.pinFolder"
    const MovePinUp         = "scope.explore.pinFolder.moveUp"
    const MovePinDown       = "scope.explore.pinFolder.moveDown"
    const MovePinTo         = "scope.explore.pinFolder.moveTo"
    const FolderTree        = "scope.explore.folderTree"
    const FolderTreeRead    = "scope.explore.folderTree.get"
    const CollapseAll       = "scope.explore.folderTree.collapseAll"
    const TreeFiles         = "scope.explore.folderTree.files"
    const ToggleSection     = "scope.explore.folderTree.toggleSection"
    const EditLocation      = "scope.explore.location"
    const ChooseFolder      = "scope.explore.chooseFolder"
    const OpenPlace         = "scope.explore.openPlace"
    const Places            = "scope.places"
    const CopyLocation      = "scope.explore.location.copy"
    const OpenSystemFolder  = "scope.explore.location.openSystem"
    const RevealArchive     = "scope.explore.location.revealArchive"
    const SearchFolder      = "scope.explore.searchFolder"
    const SearchBelow       = "scope.explore.searchBelow"
    const StopSearch        = "scope.explore.stopSearch"
    const SkippedPlaces     = "scope.explore.skippedPlaces"
    const SearchRead        = "scope.explore.searchBelow.get"
    const ShowInItsFolder   = "scope.explore.showInItsFolder"
    const ClearFilter       = "scope.explore.clearFilter"
    const RemoveCriterion   = "scope.explore.removeCriterion"
    const HiddenItems       = "scope.explore.hiddenItems"
    const SortName          = "scope.explore.sort.name"
    const SortType          = "scope.explore.sort.type"
    const SortSize          = "scope.explore.sort.size"
    const SortModified      = "scope.explore.sort.modified"
    const SortPacked        = "scope.explore.sort.packed"
    const SortMethod        = "scope.explore.sort.method"
    const SortPermissions   = "scope.explore.sort.permissions"
    const SortAscending     = "scope.explore.sort.ascending"
    const SortDescending    = "scope.explore.sort.descending"
    const FilterAll         = "scope.explore.filter.all"
    const FilterVideos      = "scope.explore.filter.videos"
    const FilterImages      = "scope.explore.filter.images"
    const FilterAudio       = "scope.explore.filter.audio"
    const FilterDocuments   = "scope.explore.filter.documents"
    const FilterSubtitles   = "scope.explore.filter.subtitles"
    const FilterArchives    = "scope.explore.filter.archives"
    const FilterFolders     = "scope.explore.filter.folders"
    const OnlineMovies      = "scope.explore.onlineMovies"
    const OnlineMusic       = "scope.explore.onlineMusic"
    const GeneralOptions    = Viewer.GeneralOptionsCommand
    const ChooseMusic       = "scope.explore.chooseMusic"
    const OpenChosen        = "scope.explore.openChosen"
    const ExtractAll        = "scope.explore.extractAll"
    const ExtractChosen     = "scope.explore.extractChosen"
    const TestArchive       = "scope.archive.testArchive"
    const CancelArchiveTest = "scope.archive.cancelArchiveTest"
    const AlbumPlay         = "scope.explore.album.play"
    const AlbumShuffle      = "scope.explore.album.shuffle"
    const ArtworkOnline     = "scope.explore.artwork.online"
    const ArtworkLocal      = "scope.explore.artwork.local"
    const ThumbnailCaptions = "scope.explore.thumbnailCaptions"
    const ColumnsFit        = "scope.explore.columns.fit"
    const ColumnsReset      = "scope.explore.columns.reset"
    const TextLongestLine   = "scope.text.longestLine"

    const ModeAuto = "scope.explore.mode.auto"
    const ModeRead = "scope.explore.mode.get"
    const TreeMode = "scope.explore.mode.toggleTree"

    const GroupsRead = "scope.explore.groups.get"
    const JumpToName = "scope.explore.jumpToName"

    // Each family is ordered like its matching Explorer enum.
    const Modes = ["scope.explore.mode.0", "scope.explore.mode.1", "scope.explore.mode.2",
                   "scope.explore.mode.3", "scope.explore.mode.4", ModeAuto]
    const ModeOptions = [ModeAuto, Modes[0], Modes[1], Modes[2], Modes[3], Modes[4]]
    const Boards      = ["scope.explore.board.0", "scope.explore.board.1", "scope.explore.board.2",
                         "scope.explore.board.3"]
    const Artwork = [ArtworkOnline, ArtworkLocal]

    // The columns of the Details listing a reader can show, ordered like `ExplorerColumn` after the name.
    const Columns = ["scope.explore.column.type", "scope.explore.column.size", "scope.explore.column.modified",
                     "scope.explore.column.duration", "scope.explore.column.created", "scope.explore.column.accessed",
                     "scope.explore.column.attributes", "scope.explore.column.dimensions", "scope.explore.column.lines"]
    const KindFilters = [FilterAll, FilterVideos, FilterImages, FilterAudio,
                         FilterDocuments, FilterSubtitles, FilterArchives, FilterFolders]
}

// Files the lens lists in one section for a query typed without the `/` prefix, which stands
// beside every other kind of answer, and with it, which asks for files alone.
const LensFilesBeside = 5_u64
const LensFilesAlone  = 64_u64

// The most lines of the open file the lens shows for a query, and the most of the file it reads
// to find them.
const LensLinesShown = 8_u64
const LensFileLimit  = 8 * 1024 * 1024_u64

// The viewers whose own lens source answers `:`, each with the positions it reads: rows, cells,
// pages, instants, offsets or chapters. Text, code and Markdown are answered here, by their lines.
const ViewersAnsweringPositions: [11] string = ["table", "xlsx", "ods", "pdf", "comic", "video", "sound", "hex", "binary", "epub", "subtitle"]

private struct ExplorerModeReading
{
    choice: ExplorerMode
    layout: ExplorerMode
}

struct ExplorerSearchReading
{
    below:   bool     // Whether a query looks below the folder.
    active:  bool     // Whether the listing shows results.
    running: bool
    stopped: bool     // Whether the reader ended it early.
    limited: bool     // Whether it ended at a bound of its own.
    query:   String
    scanned: u64     // Files and folders read.
    matches: u64
    skipped: u64     // Places it did not enter.
    places:  Array!{String}     // The first of them, each with its reason.
}

private struct ExplorerFolderTreeReading
{
    open:    bool
    visible: bool
}

// Says what reading a file with the viewer `key` gives, for the second line of its choice.
func viewerChoiceDetail(key: string, recommended: bool)->string
{
    let text = appStrings()
    switch
    {
    case recommended:                     return text.scene_ViewRecommended
    case key == "binary" or key == "hex": return text.scene_ViewBytes
    case key == "code" or key == "text":  return text.scene_ViewRaw
    case key == "archive":                return text.scene_ViewArchive
    case key == "comic":                  return text.scene_ViewComic
    case key == "docx" or key == "odt" or key == "rtf": return text.scene_ViewDocument
    case key == "pdf":                    return text.scene_ViewPdf
    case key == "epub":                   return text.scene_ViewBook
    case key == "font":                   return text.scene_ViewFont
    case key == "html":                   return text.scene_ViewPage
    case key == "markdown":               return text.scene_ViewMarkdown
    case key == "notebook":               return text.scene_ViewNotebook
    case key == "image":                  return text.scene_ViewPicture
    case key == "video":                  return text.scene_ViewFilm
    case key == "sound":                  return text.scene_ViewSound
    case key == "midi":                   return text.scene_ViewMidi
    case key == "model":                  return text.scene_ViewModel
    case key == "xlsx" or key == "ods":   return text.scene_ViewSheets
    case key == "table":                  return text.scene_ViewTable
    case key == "pptx" or key == "odp":   return text.scene_ViewSlides
    case key == "odg":                    return text.scene_ViewDrawing
    case key == "shortcut":               return text.scene_ViewShortcut
    case key == "subtitle":               return text.scene_ViewCaptions
    case key == "trace":                  return text.scene_ViewTrace
    default: return ""
    }
}

impl ViewerWindow
{
    // Registers the commands of the views on screen: this document first, so that a name runs on
    // its own view, then the other documents of the workspace, each under its file.
    mtd registerViewCommands(catalog: *Commands.Catalog) fail
    {
        try registerFileIndexCommands(catalog)
        try .registerIndexRestartCommand(catalog)
        try .registerDriverCacheCommand(catalog)
        try .registerLocationCommands(catalog)
        try .registerDocumentCommands(catalog)
        if .isExploring()
        {
            let explorer = unwrap .explorer
            let strings  = appStrings()
            let read     = Commands.Binding{spec: {name: ViewerCommands.ModeRead, title: strings.explore_ReadMode,
                                                   description: strings.help_ExploreModeRead},
                                            disabled: not explorer.listingMatchesRequest,
                                            invoke: func|explorer|(_, arguments, receive) fail
                                        {
                                            if arguments.count
                                            {
                                                fail BadParameterError{"Reading the listing mode takes no arguments"}
                                            }

                                            if receive
                                            {
                                                let choice = explorer.treeMode ? ExplorerMode.Tree : explorer.modeChoice
                                                let layout = explorer.treeMode ? ExplorerMode.Tree : explorer.mode
                                                try receive(ExplorerModeReading{choice, layout})
                                            }
                                        }}
            let tree = Commands.Binding{spec: {name: ViewerCommands.FolderTreeRead, title: strings.explore_ReadFolderTree,
                                               description: strings.help_ReadFolderTree},
                                        invoke: func|owner = me|(_, arguments, receive) fail
                                        {
                                            if arguments.count
                                            {
                                                fail BadParameterError{"Reading the folder tree takes no arguments"}
                                            }

                                            if receive
                                            {
                                                let pane = owner.workspace?.folderTreeWindow()
                                                try receive(ExplorerFolderTreeReading{pane != null, pane?.isVisible() orelse false})
                                            }
                                        }}
            let search = Commands.Binding{spec: {name: ViewerCommands.SearchRead, title: strings.explore_ReadSearch,
                                                 description: strings.help_ReadSearch},
                                          invoke: func|explorer|(_, arguments, receive) fail
                                          {
                                              if arguments.count
                                              {
                                                  fail BadParameterError{"Reading the search takes no arguments"}
                                              }

                                              if receive
                                              {
                                                  let state = ref explorer.search
                                                  with var reading: ExplorerSearchReading
                                                  {
                                                      .below   = state.below
                                                      .active  = state.active
                                                      .running = state.running
                                                      .stopped = state.stopped
                                                      .limited = state.progress.limited
                                                      .query   = explorer.filter.text()
                                                      .scanned = state.progress.scanned
                                                      .matches = state.progress.matches
                                                      .skipped = state.progress.skipped
                                                  }

                                                  for ref place in state.skipped
                                                  {
                                                      reading.places.add(Format.toString("%: %", explorerSkipReasonText(place.reason), place.path))
                                                  }

                                                  try receive(reading)
                                              }
                                          }}
            let pin = Commands.Binding{spec: {name: ViewerCommands.PinFolder, title: strings.explore_PinFolder,
                                              description: "Toggle whether a folder is pinned in Places.",
                                              argumentHelp: "Use path: with a folder to toggle its pin, or omit it to use the current folder.",
                                              argumentType: PathOptions},
                                       invoke: func|owner = me|(_, arguments, _) fail
                                       {
                                           var options: PathOptions
                                           if arguments.count
                                           {
                                               discard try Commands.parse(ref options, arguments)
                                               if options.path.isEmpty()
                                               {
                                                   fail BadParameterError{"Pinning needs a folder"}
                                               }
                                           }

                                           if not owner.runCommand(ViewerCommands.PinFolder, options.path)
                                           {
                                               fail BadParameterError{"Pinning needs a folder"}
                                           }
                                       }}
            let moveColumn = Commands.Binding{spec: {name: "scope.explorer.moveColumn", title: strings.explore_MoveColumn,
                                                     description: strings.help_ExploreMoveColumn,
                                                     argumentHelp: "Use column: with the column to move and position: with its new place, 1 being the one after the name.",
                                                     argumentType: ExplorerColumnPlace},
                                              invoke: func|explorer|(_, arguments, _) fail
                                              {
                                                  var options: ExplorerColumnPlace
                                                  discard try Commands.parse(ref options, arguments)
                                                  if options.column == .Name or options.column == .Location or not options.position
                                                  {
                                                      fail BadParameterError{"A column other than the name moves to a position from 1"}
                                                  }

                                                  explorer.moveColumn(options.column, options.position + (explorer.search.active ? 1_u32 : 0_u32))
                                              }}
            try catalog.add("scope.explorer", strings.explore_View, [read, tree, search, explorerGroupsCommand(explorer), explorerJumpCommand(explorer), pin, moveColumn])
        }

        let workspace = .workspace
        if not workspace
        {
            return
        }

        for scene in workspace.scenes where scene
        {
            for ref view in scene.views
            {
                if let document = view.document where document != me
                {
                    try document.registerDocumentCommands(catalog)
                }
            }
        }
    }

    // Registers the commands of the view this document shows, once its file is loaded, under the
    // name of the file: the lens heads them with it.
    private mtd registerDocumentCommands(catalog: *Commands.Catalog) fail
    {
        if .isLocationViewer() and .locationView.commandSource
        {
            try .locationView.commandSource(catalog, .locationRequest.paths[0])
        }

        if .pendingFile.isEmpty() and .activeChoiceIndex < .instances.count
        {
            let session = ref .instances[.activeChoiceIndex]
            if let source = session.commandSource where session.view and session.view == .currentView
            {
                try source(catalog, Path.fileName(.currentFile) orelse .currentFile.toString())
            }
        }
    }

    // Creates the lens, registers every command of the window under its family, and the sources
    // that answer with the viewer choices, the basic file and view actions, and viewer controls.
    private mtd createLens()
    {
        with .lens = Lens.View.create(me)
        {
            .addHelp(func(id)->string => commandHelp(id))
            .addCatalogSource(func|window = me|(catalog) fail { try window.registerViewCommands(catalog) })
            if me.workspace
            {
                .wndFlags.add(.TopMost)
                .addRestSource(func|window = me|(results) { window.describeScenes(results, atRest: true) })
            }

            // In Explorer, make the folder the subject of the empty-query lens. A document keeps
            // the file and view actions at the door, ahead of viewer-specific choices and controls.
            .addRestSource(func|window = me|(results)
            {
                if not window.isExploring()
                {
                    return
                }

                let section = results.addSection(appStrings().lens_Folder)
                for entry in window.index.locations where not window.explorer!.listing.isArchive
                {
                    window.lens.addCommandRows(section, [entry.openCommand.toString()], enabledOnly: true)
                }

                window.lens.addCommandRows(section,
                                           [ViewerCommands.OpenChosen, SceneCommands.CompareSelection, ViewerCommands.Up, ViewerCommands.Refresh,
                                            ViewerCommands.EditLocation, ViewerCommands.Back, ViewerCommands.Forward],
                                           enabledOnly: true)
            })
            .addRestSource(func|window = me|(results)
            {
                let section = results.addSection(appStrings().lens_File)
                if window.isExploring()
                {
                    window.lens.addCommandRows(section, [ViewerCommands.Open, ViewerCommands.Close], enabledOnly: true)
                    return
                }

                window.lens.addCommandRows(section,
                                           [ViewerCommands.Open, ViewerCommands.Explore,
                                            ViewerCommands.ReturnToExplorer, ViewerCommands.Print, ViewerCommands.Close],
                                           enabledOnly: true)

                // A search names them at any time; at rest they take room only while they lead somewhere.
                window.lens.addCommandRows(section, [ViewerCommands.DocumentBack, ViewerCommands.DocumentForward], enabledOnly: true)
            })
            .addRestSource(func|window = me|(results)
            {
                let section = results.addSection(appStrings().lens_View)
                window.lens.addCommandRows(section,
                                           [ViewerCommands.Outline, ViewerCommands.SidePanel, ViewerCommands.FullScreen, ViewerCommands.GeneralOptions],
                                           enabledOnly: true)
            })
            .addRestSource(func|window = me|(results) { window.describeViewerChoices(results) })
            for entry in me.index.locations
            {
                .addCommand(func()->string => appStrings().lens_Folder, entry.chooseCommand, inMenu: false)
                .addCommand(func()->string => appStrings().lens_Folder, entry.openCommand, inMenu: false)
            }

            .addRestSource(func|window = me|(results) { window.describeViewerCommands(results) })
            .addSource(.Action, func|window = me|(results) { window.describeViewerChoices(results) })
            .addSource(.Action, func|window = me|(results) { window.describeViewerCommands(results) })
            .addSource(.File, func|window = me|(results) { window.describeFiles(results) })
            .addSource(.Line, func|window = me|(results) { window.describeFileLines(results) }, showLink: func|window = me|()->bool => window.canGoToLine())
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.Open, func()->string => appStrings().search_Open)
            .addCommands(func()->string => appStrings().lens_File,
                         [ViewerCommands.OpenSibling, ViewerCommands.ChooseViewer, ViewerCommands.RevealOffset],
                         inLens: false,
                         inMenu: false)
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.Explore, func()->string => appStrings().search_Browse)
            .addCommands(func()->string => appStrings().lens_File, [ViewerCommands.Close, ViewerCommands.ReturnToExplorer, ViewerCommands.Reload, ViewerCommands.Print])
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.DocumentBack, func()->string => appStrings().search_Back, menuFamily: func()->string => appStrings().lens_Find, menuSection: 3)
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.DocumentForward, func()->string => appStrings().search_Forward, menuFamily: func()->string => appStrings().lens_Find, menuSection: 3)
            .addCommands(func()->string => appStrings().lens_File, [ViewerCommands.PreviousFile, ViewerCommands.NextFile], menuSection: 1)
            .addCommands(func()->string => appStrings().lens_File,
                         [ViewerCommands.ComputeSha256, ViewerCommands.CancelSha256, ViewerCommands.CopySha256],
                         inMenu: false)
            .addCommands(func()->string => appStrings().lens_File,
                         [ViewerCommands.ExploreContents, ViewerCommands.OpenDefault, ViewerCommands.OpenWith, ViewerCommands.Locate,
                          ViewerCommands.CopyPath, ViewerCommands.CopyName, ViewerCommands.Forget],
                         menuGroup: func()->string => appStrings().menu_ThisFile)
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.OpenLink, inMenu: false)
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.SameKind, inMenu: false)
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.CopyFileFacts, inMenu: false)
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.ViewerRecent, menuSection: 2)
            .addCommands(func()->string => appStrings().lens_File, [ViewerCommands.ClearViewerRecent, ViewerCommands.KeepViewerRecent, ViewerCommands.OpenViewerRecent], inMenu: false)
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.ClearHistory, menuSection: 2)
            .addCommands(func()->string => appStrings().lens_Folder, [ViewerCommands.Back, ViewerCommands.Forward, ViewerCommands.Up, ViewerCommands.Refresh])
            .addCommand(func()->string => appStrings().lens_Folder, ViewerCommands.ClearCaches, inMenu: false)
            .addCommands(func()->string => appStrings().lens_Folder,
                         [ViewerCommands.EditLocation, ViewerCommands.CopyLocation,
                          ViewerCommands.OpenSystemFolder, ViewerCommands.RevealArchive],
                         menuSection: 1)
            .addCommand(func()->string => appStrings().lens_Folder, ViewerCommands.OpenPlace, inMenu: false)
            // The two root destinations stay in the house menu and the lens. A file
            // should not gain a separate Folder menu just for the picker.
            .addCommand(func()->string => appStrings().lens_Folder, ViewerCommands.ChooseFolder, inMenu: false)
            .addCommand(func()->string => appStrings().lens_Folder, ViewerCommands.Places, inMenu: false)
            .addCommand(func()->string => appStrings().lens_Folder, ViewerCommands.FolderTree, inMenu: false)
            .addCommand(func()->string => appStrings().lens_File, ViewerCommands.ViewAs, inMenu: false)
            .addCommands(func()->string => appStrings().lens_Folder,
                         [ViewerCommands.CollapseAll, ViewerCommands.TreeFiles, ViewerCommands.ToggleSection, ViewerCommands.MovePinUp, ViewerCommands.MovePinDown, ViewerCommands.MovePinTo],
                         inMenu: false)
            .addCommand(func()->string => appStrings().lens_Folder, ViewerCommands.PinFolder, menuSection: 1)
            .addCommands(func()->string => appStrings().lens_Folder,
                         [ViewerCommands.SearchBelow, ViewerCommands.SearchFolder, ViewerCommands.StopSearch,
                          ViewerCommands.SkippedPlaces, ViewerCommands.ShowInItsFolder, ViewerCommands.ClearFilter,
                          ViewerCommands.RemoveCriterion],
                         inMenu: false)
            .addCommand(func()->string => appStrings().lens_View, ViewerCommands.HiddenItems, inMenu: false)

            // The explorer's own sort, kind and view menus, and the actions of what it holds,
            // stay direct controls and lens rows.
            .addCommands(func()->string => appStrings().lens_Folder,
                         [ViewerCommands.SortName,
                          ViewerCommands.SortType,
                          ViewerCommands.SortSize,
                          ViewerCommands.SortModified,
                          ViewerCommands.SortPacked,
                          ViewerCommands.SortMethod,
                          ViewerCommands.SortPermissions,
                          ViewerCommands.SortAscending,
                          ViewerCommands.SortDescending,
                          ViewerCommands.FilterAll,
                          ViewerCommands.FilterVideos,
                          ViewerCommands.FilterImages,
                          ViewerCommands.FilterAudio,
                          ViewerCommands.FilterDocuments,
                          ViewerCommands.FilterSubtitles,
                          ViewerCommands.FilterArchives,
                          ViewerCommands.FilterFolders,
                          ViewerCommands.OnlineMovies,
                          ViewerCommands.OnlineMusic,
                          ViewerCommands.ChooseMusic,
                          ViewerCommands.OpenChosen,
                          ViewerCommands.ExtractAll,
                          ViewerCommands.ExtractChosen,
                          ViewerCommands.TestArchive,
                          ViewerCommands.CancelArchiveTest,
                          ViewerCommands.AlbumPlay,
                          ViewerCommands.AlbumShuffle],
                         inMenu: false)
            .addCommands(func()->string => appStrings().lens_View, ViewerCommands.ModeOptions, inMenu: false)
            .addCommand(func()->string => appStrings().lens_View, ViewerCommands.TreeMode, inMenu: false)
            .addCommand(func()->string => appStrings().lens_View, ViewerCommands.ThumbnailCaptions, inMenu: false)
            .addCommands(func()->string => appStrings().explore_Columns, ViewerCommands.Columns, inMenu: false)
            .addCommands(func()->string => appStrings().explore_Columns, [ViewerCommands.ColumnsFit, ViewerCommands.ColumnsReset], inMenu: false)
            .addCommands(func()->string => appStrings().lens_View, ViewerCommands.Boards, inMenu: false)
            .addCommands(func()->string => appStrings().lens_Artwork, ViewerCommands.Artwork, inMenu: false)
            .addCommands(func()->string => appStrings().lens_Find, [ViewerCommands.GoToLine, ViewerCommands.Find, ViewerCommands.FindNext,
                                                                    ViewerCommands.FindPrevious, ViewerCommands.SearchResults, ViewerCommands.SearchProjection, ViewerCommands.SearchMatch])
            .addCommands(func()->string => appStrings().lens_Find,
                         [ViewerCommands.SearchMode, ViewerCommands.FilterMode, ViewerCommands.MatchCase,
                          ViewerSearchResults.ContextCommand,
                          ViewerCommands.WholeWord, ViewerCommands.RegularExpression],
                         inMenu: false)
            .addCommand(func()->string => appStrings().lens_View, ViewerCommands.FullScreen, func()->string => appStrings().search_FullScreen)
            .addCommands(func()->string => appStrings().lens_View, [ViewerCommands.Information, ViewerCommands.Outline, ViewerCommands.SidePanel])
            .addCommand(func()->string => appStrings().lens_View, ViewerCommands.GeneralOptions, menuFamily: func()->string => Gui.strings().lens_Application, menuSection: 1)
            .addCommands(func()->string => appStrings().lens_Playback,
                         [ViewerCommands.PlayOnce, ViewerCommands.PlayRepeat, ViewerCommands.PlayFolder, ViewerCommands.PlayShuffle])

            // The Commands glyph opens these families from its root, in this order.
            .addMenuFamily(func()->string => appStrings().lens_File)
            .addMenuFamily(func()->string => appStrings().scene_SceneList)
            .addMenuFamily(func()->string => appStrings().lens_View)
            .addMenuFamily(func()->string => appStrings().lens_Find)
            .addMenuFamily(func()->string => appStrings().lens_Folder)
            .addMenuFamily(func()->string => appStrings().lens_Playback)
            .addMenuFamily(func()->string => Gui.strings().lens_Application)
        }

        // Options, Theme and Language are together. About and Quit follow in the last section.
        .appearanceButton.addToLens(.lens)
        .lens.addCommand(func()->string => Gui.strings().lens_Application, ViewerCommands.About, menuSection: 2, inLens: false)
        .lens.addCommand(func()->string => Gui.strings().lens_Application, ViewerCommands.Quit, menuSection: 2)
        if .workspace
        {
            .addSceneCommands()
        }

        // The lens uses one chord everywhere.
        .registerKeyShortcut(.Control, .Space, ViewerCommands.Lens)
        .registerKeyShortcut(.Alt, .F4, ViewerCommands.Quit)
        .registerKeyShortcut(.None, .Escape, ViewerCommands.Dismiss)
        .registerKeyShortcut(.None, .I, ViewerCommands.Information)
        .registerKeyShortcut(Input.KeyModifiers.Control | .Shift, .O, ViewerCommands.Outline)
        .registerKeyShortcut(.Control, .O, ViewerCommands.Open)
        .registerKeyShortcut(.Control, .E, ViewerCommands.Explore)
        .registerKeyShortcut(.None, .F5, ViewerCommands.Reload)
        .registerKeyShortcut(.Shift, .F8, ViewerCommands.PreviousFile)
        .registerKeyShortcut(.None, .F8, ViewerCommands.NextFile)
        .registerKeyShortcut(.None, .F9, Viewers.Model.ModelCommands.ToggleProfile)
        .registerKeyShortcut(.Control, .P, ViewerCommands.Print)
        .registerKeyShortcut(.Control, .F, ViewerCommands.Find)
        .registerKeyShortcut(.Control, .G, ViewerCommands.GoToLine)
        .registerKeyShortcut(.None, .F3, ViewerCommands.FindNext)
        .registerKeyShortcut(.Shift, .F3, ViewerCommands.FindPrevious)
        .registerKeyShortcut(.None, .F11, ViewerCommands.FullScreen)
        .registerKeyShortcut(.Alt, .Left, ViewerCommands.Back)
        .registerKeyShortcut(.Alt, .Right, ViewerCommands.Forward)
        .registerKeyShortcut(.Alt, .Up, ViewerCommands.Up)
        .registerKeyShortcut(.Alt, .Down, ViewerCommands.ExploreContents)
        .registerKeyShortcut(.Control, .L, ViewerCommands.EditLocation)
        .registerKeyShortcut(Input.KeyModifiers.Control | .Shift, .C, ViewerCommands.CopyPath)
        .registerKeyShortcut(.Control, .D1, ViewerCommands.Modes[0])
        .registerKeyShortcut(.Control, .D2, ViewerCommands.Modes[1])
        .registerKeyShortcut(.Control, .D3, ViewerCommands.Modes[2])
        .registerKeyShortcut(.Control, .D4, ViewerCommands.Modes[3])
        .registerKeyShortcut(.Control, .D5, ViewerCommands.Modes[4])
    }

    // Answers the lens with the viewers that can show the open file, the one in use underlined, or
    // with the ways of showing the explored folder: one exclusive choice, shown as one row.
    private mtd describeViewerChoices(results: *Lens.Results)
    {
        if not .acceptsViewCommands()
        {
            return
        }

        let texts = appStrings()
        let typed:   String = results.query
        let query = typed.toString()
        var section: maybe *Lens.Section

        // A query naming the choice brings every viewer. The label is the same for each of them,
        // so it is matched once.
        let viewAsAnswers = Lens.match(results.folded, texts.lens_ViewAs).matched
        if .isExploring()
        {
            let explorer = unwrap .explorer
            if not query.count
            {
                section        = results.addSection(texts.lens_ViewAs)
                section.inline = true
                .lens.addCommandRows(section, ViewerCommands.ModeOptions)
            }

            if explorer.listing.isArchive
            {
                let choices = .index.choices(explorer.listing.path)
                var viewers: maybe *Lens.Section
                for choice in choices
                {
                    let plugin = ref .index.plugins[choice.pluginIndex]
                    let name   = plugin.displayName()
                    var found  = Lens.match(results.folded, name)
                    if not found.matched and not viewAsAnswers
                    {
                        continue
                    }

                    if not viewers
                    {
                        viewers        = results.addSection(texts.lens_ViewAs)
                        viewers.inline = true
                    }

                    with let entry = viewers.addEntry(name, #move found)
                    {
                        .checked = choice.key == "archive"
                        .glyph   = me.pluginIcon(plugin)
                        .id      = ViewerCommands.ChooseViewer
                        .arguments.add(Format.toString("viewer: %", choice.key))
                    }
                }
            }

            return
        }

        if .choices.count < 2
        {
            return
        }

        for choice, index in .choices
        {
            let plugin = ref .index.plugins[choice.pluginIndex]
            let name   = plugin.displayName()
            var found  = Lens.match(results.folded, name)
            if not found.matched and not viewAsAnswers
            {
                continue
            }

            if not section
            {
                section        = results.addSection(texts.lens_ViewAs)
                section.inline = true
            }

            with let entry = section.addEntry(name, #move found)
            {
                .checked = index == me.activeChoiceIndex
                .glyph   = me.pluginIcon(ref me.index.plugins[choice.pluginIndex])
                .id      = ViewerCommands.ChooseViewer
                .arguments.add(Format.toString("viewer: %", choice.key))
            }
        }
    }

    // Offers every compatible reader at the file itself. The first entry restores the
    // registry's original choice, even after the Archive alternative opened an explorer page.
    // Reports whether the document can be read another way: a file with several viewers, or an
    // archive listed as a folder, which its own reader can open back.
    private mtd offersViewerChoice()->bool
    {
        if .isExploring()
        {
            return .explorer and .explorer.listing.isArchive and .explorer.listingMatchesRequest
        }

        return .choices.count >= 2
    }

    internal mtd createViewerChoicesMenu()->*MenuCtrl
    {
        let menu = MenuCtrl.createPopup(me, owner: me)
        if .isExploring() and .explorer and .explorer.listing.isArchive
        {
            let choices = .index.choices(.explorer.listing.path)
            .fillViewerChoicesMenu(menu, choices.toSlice(), "archive")
        }
        else
        {
            let active = .activeChoiceIndex < .choices.count ? .choices[.activeChoiceIndex].key.toString() : ""
            .fillViewerChoicesMenu(menu, .choices.toSlice(), active)
        }

        return menu
    }

    private mtd fillViewerChoicesMenu(menu: *MenuCtrl, choices: [..] const ViewerPluginChoice, active: string)
    {
        for ref choice, index in choices
        {
            if index == 1
            {
                menu.addSeparator()
            }

            let plugin = ref .index.plugins[choice.pluginIndex]
            let name   = plugin.displayName()
            let item   = menu.addRadioItem(name, Format.toString("scope.viewer.choice.%", index), checked: choice.key == active)
            item.icon   = .pluginIcon(plugin)
            item.detail = viewerChoiceDetail(choice.key.toString(), recommended: index == 0)
        }
    }

    private mtd showViewerChoicesMenu()
    {
        // Opens under the button of the pane bar, or else its path, or the caption button.
        let menu = .createViewerChoicesMenu()
        var button: *IconButton = .paneBar.choices
        if .isExploring() and .explorer
        {
            button = .explorer.moreButton
        }

        var selected: maybe string
        if button.isLocallyVisible()
        {
            selected = menu.doModal(button, autoDestroy: true)
        }
        else
        {
            let address = .paneBar.address
            selected = menu.doModal(address.localToSurface(Math.Point{0, address.position.height}), autoDestroy: true)
        }

        let choice = selected orelse ""
        if not choice.count
        {
            return
        }

        for index in .index.plugins.count where choice == Format.toString("scope.viewer.choice.%", index)
        {
            if .isExploring() and .explorer and .explorer.listing.isArchive
            {
                let choices = .index.choices(.explorer.listing.path)
                if index < choices.count
                {
                    .sendCommandEvent(ViewerCommands.ChooseViewer, choices[index].key)
                }
            }
            else if index < .choices.count
            {
                .sendCommandEvent(ViewerCommands.ChooseViewer, .choices[index].key)
            }

            return
        }
    }

    internal mtd chooseViewerFromMenu(index: u32)
    {
        if .isExploring() and .explorer and .explorer.listing.isArchive
        {
            let fileName = String.from(.explorer.listing.path)
            let choices  = .index.choices(fileName)
            if index >= choices.count or choices[index].key == "archive"
            {
                return
            }

            .setFileViewer(fileName, choices[0].key, choices[index].key)
            .queueFile(fileName)
            return
        }

        .selectViewer(index)
    }

    private mtd chooseViewerByKey(key: string)
    {
        if .isExploring() and .explorer and .explorer.listing.isArchive
        {
            let choices = .index.choices(.explorer.listing.path)
            for choice, index in choices where choice.key == key
            {
                .chooseViewerFromMenu(cast(u32, index))
                return
            }

            return
        }

        for choice, index in .choices where choice.key == key
        {
            .selectViewer(cast(u32, index))
            return
        }
    }

    private mtd activeViewerCommands()->maybe *ViewerSession
    {
        if not .acceptsViewCommands() or
           .activeChoiceIndex >= .instances.count or
           .activeChoiceIndex >= .choices.count
        {
            return null
        }

        let instance = ref .instances[.activeChoiceIndex]
        return instance.view and instance.lensSource ? instance : null
    }

    private mtd activeDocumentOutline()->maybe *DocumentOutline
    {
        if .acceptsViewCommands() and .currentSidePanelHost
        {
            if .currentSidePanelHost.childById("scope.outline") is DocumentOutline as outline
            {
                return outline
            }
        }

        return null
    }

    // Answers the lens with the rows of the viewer on screen, under its name.
    private mtd describeViewerCommands(results: *Lens.Results)
    {
        if .isLocationViewer() and .locationView.lensSource
        {
            let plugin  = unwrap .index.locationPlugin(.locationRequest.key)
            var entries = Viewer.LensEntries.create(results, plugin.plugin.name(), .theme())
            entries.commandTarget = me
            .locationView.lensSource(ref entries)
        }

        if let instance = .activeViewerCommands()
        {
            let plugin  = ref .index.plugins[.choices[.activeChoiceIndex].pluginIndex]
            var entries = Viewer.LensEntries.create(results, plugin.displayName(), .theme())
            entries.commandTarget = me
            instance.lensSource!(ref entries)
        }

        .activeDocumentOutline()?.describeHeadingCommands(results, me)
        .searchResults.describeContextCommands(results)
    }

    // Resolves the active viewer's named actions through normal GUI command routing.
    mtd resolveViewerCommand(id: WndId)->Viewer.LensEntries
        where result from me or id
    {
        var entries = Viewer.LensEntries.resolve(id, .theme())
        if .isLocationViewer() and .locationView.lensSource
        {
            .locationView.lensSource(ref entries)
        }

        if let instance = .activeViewerCommands()
        {
            instance.lensSource!(ref entries)
        }

        return entries
    }

    // Answers the lens with the lines of the open document that hold the query, under "In This
    // File", in the order of the file, each led by its number in mono; `:` and a number go to that
    // line, and a second number after another colon to that column of it. Code, text and Markdown
    // answer, as documents read line by line; a table, a workbook, a PDF, a comic, a film, a
    // recording and a subtitle track answer `:` themselves, with their rows, cells, pages, instants
    // and cues.
    private mtd describeFileLines(results: *Lens.Results)
    {
        if not .acceptsViewCommands()
        {
            return
        }

        if let comparison = .lineComparison()
        {
            comparison.describeLine(results)
            return
        }

        if .isExploring() or .currentFile.isEmpty()
        {
            return
        }

        if .activeChoiceIndex >= .instances.count or .activeChoiceIndex >= .choices.count
        {
            return
        }

        let key = .choices[.activeChoiceIndex].key
        if results.prefix == .Line and Slice.contains(ViewersAnsweringPositions, key.toString())
        {
            .describeViewerCommands(results)
            return
        }

        if key != "text" and key != "code" and key != "markdown"
        {
            return
        }

        if not .instances[.activeChoiceIndex].revealMatch
        {
            return
        }

        // Plain text resolves typed positions with its active decoder and line counter. Other
        // text-like viewers keep the shared UTF-8 search path below.
        if key == "text"
        {
            let view = assume cast(*Viewers.PlainText.Panel, .instances[.activeChoiceIndex].view)
            if view.describeTypedPosition(results)
            {
                return
            }
        }

        let typed: String = results.query
        let query         = Latin1.trim(typed.toString())
        if not query.count
        {
            return
        }

        let bytes = .lensFileBytes()
        if bytes.isEmpty()
        {
            return
        }

        let texts   = appStrings()
        let content = cast(string, bytes.toSlice())
        let starts  = .lensLineStarts.toSlice()

        // A number after `:` is a line to go to, and a second one after another colon the column
        // there, counted in characters from 1.
        var number    = true
        var separator = Swag.U64.Max
        for c, at in query
        {
            if c == ':' and separator == Swag.U64.Max and at > 0 and at + 1 < query.count
            {
                separator = at
            }
            else if not Latin1.isDigit(c)
            {
                number = false
            }
        }

        if results.prefix == .Line and number
        {
            let lineText = separator == Swag.U64.Max ? query : query[0 until separator]
            let wanted   = catch StrConv.toU64(lineText)
            {
                return
            }
            if not wanted or wanted > starts.count
            {
                return
            }

            let start   = starts[wanted - 1]
            let section = results.addSection(texts.lens_InFile)
            if separator == Swag.U64.Max
            {
                with let entry = section.addEntry(Format.toString(texts.lens_GoToLine, wanted))
                {
                    .lead = Format.toString("%", wanted)
                    .id   = ViewerCommands.RevealOffset
                    .arguments.add(Format.toString("offset: %", start))
                }

                return
            }

            // A column past the end of the line stops at its end, and the row says where.
            let column  = catch StrConv.toU64(query[separator + 1 to]) orelse 1
            var offset  = start
            var reached = 1_u64
            while reached < column and
                  offset < content.count and
                  content[offset] != '\n' and
                  content[offset] != '\r'
            {
                offset += 1
                while offset < content.count and (content[offset] & 0xC0) == 0x80
                {
                    offset += 1
                }

                reached += 1
            }

            with let entry = section.addEntry(Format.toString(texts.lens_GoToLineColumn, wanted, reached))
            {
                .lead = Format.toString("%:%", wanted, reached)
                .id   = ViewerCommands.RevealOffset
                .arguments.add(Format.toString("offset: %", offset))
            }

            return
        }

        // Every line holding the query, without regard to case; the first few stand as rows. The
        // whole file is searched at once and each hit named by the line it falls in, the search
        // resuming at the next line, so a line counts once however often it holds the query.
        var section: maybe *Lens.Section
        var found = 0_u32
        var line  = 0_u64
        var from  = 0_u64
        while from < content.count
        {
            let hit = Utf8.indexOf(content, query, from, .Latin1NoCase)
            if hit == Swag.U64.Max
            {
                break
            }

            while line + 1 < starts.count and starts[line + 1] <= hit
            {
                line += 1
            }

            let start = starts[line]
            var end   = line + 1 < starts.count ? starts[line + 1] - 1 : content.count
            if end > start and content[end - 1] == '\r'
            {
                end -= 1
            }

            found += 1
            if cast(u64, found) <= LensLinesShown
            {
                if not section
                {
                    section = results.addSection(texts.lens_InFile)
                }

                let length     = query.count
                with let entry = section.addEntry(Latin1.trim(content[start until end]))
                {
                    .lead      = Format.toString("%", line + 1)
                    .monoTitle = key == "code"
                    .id        = ViewerCommands.RevealOffset
                    .arguments.add(Format.toString("offset: %", hit))
                    .arguments.add(Format.toString("length: %", length))
                }
            }

            if line + 1 >= starts.count
            {
                break
            }

            from = starts[line + 1]
        }

        if section
        {
            section.count = found
        }
    }

    // Shows the open document at `offset` of its file, the `length` bytes there marked.
    mtd revealLensOffset(offset, length: u64)
        where ends .lensLineStarts
    {
        if .activeChoiceIndex >= .instances.count
        {
            return
        }

        let instance = ref .instances[.activeChoiceIndex]
        if not instance.revealMatch
        {
            return
        }

        let bytes = .lensFileBytes()
        if offset > bytes.count
        {
            return
        }

        let text         = cast(string, bytes.toSlice()[offset until offset + Math.min(length, bytes.count - offset)])
        let sourceOffset = .lensContentStart + Viewer.sourceByteCount(cast(string, bytes.toSlice()[until offset]), .lensEncoding)
        if .activeChoiceIndex < .choices.count and
           .choices[.activeChoiceIndex].key == Viewers.PlainText.ViewerKey and
           instance.view
        {
            let view = assume cast(*Viewers.PlainText.Panel, instance.view)
            discard view.revealLensDestination(sourceOffset, text, caret: true)
            return
        }

        discard instance.revealMatch(Viewer.SearchMatch{0, 0, sourceOffset, Viewer.sourceByteCount(text, .lensEncoding)}, text)
    }

    // Returns the bytes of the open file the lens searches, read once per opening of the file and
    // at most `LensFileLimit` of them, and notes where each of their lines starts, so that a line
    // is reached by its number without counting the lines before it at every keystroke.
    mtd lensFileBytes()->*const Array!{u8}
        where ends .lensLineStarts
    {
        var encoding = Text.Encoding.Utf8
        switch .currentView
        {
        case Viewers.PlainText.Panel as view: encoding = view.encoding
        case Viewers.Code.Panel as view:      encoding = view.encoding
        }

        if .lensBytesFile != .currentFile or .lensEncoding != encoding
        {
            .forgetLensFile()
            .lensBytesFile = .currentFile
            .lensEncoding  = encoding
            catch
            {
                var stream = try File.openRead(.currentFile)
                let size   = Math.min(try stream.size(), LensFileLimit)
                .lensBytes.resize(size)
                .lensBytes.resize(try stream.read(.lensBytes.toSlice()))
                .lensContentStart = Text.hasBom(.lensBytes.toSlice(), encoding) ? Text.bomLength(encoding) : 0
                if encoding != .Utf8 or .lensContentStart
                {
                    let decoded = Text.decode(.lensBytes.toSlice()[.lensContentStart to], encoding)
                    .lensBytes.clear()
                    .lensBytes.add(decoded.toSlice())
                }
            }
            {
                .lensBytes.clear()
            }

            // A line starts the file and each line feed starts another, even the last one.
            .lensLineStarts.add(0)
            let source = .lensBytes.toSlice()
            var at     = Utf8.indexOf(source, '\n'_rune)
            while at != Swag.U64.Max
            {
                .lensLineStarts.add(at + 1)
                at = Utf8.indexOf(source, '\n'_rune, at + 1)
            }
        }

        return ref .lensBytes
    }

    // Lets the lens read the open file again on its next question, as a file opened again or
    // reloaded may have changed since.
    mtd forgetLensFile()
    {
        .lensBytes.clear()
        .lensLineStarts.clear()
        .lensBytesFile.clear()
        .lensContentStart = 0
    }

    // Answers the lens with files to open: the recent ones, the ones beside the open file, and the
    // folders read lately. Without the `/` prefix, only a typed query brings them, a few each.
    private mtd describeFiles(results: *Lens.Results)
    {
        let alone = results.prefix == .File
        if not alone and results.query.isEmpty()
        {
            return
        }

        let texts = appStrings()
        let limit = alone ? LensFilesAlone : LensFilesBeside
        if alone and
           not results.query.isEmpty() and
           not results.collectingCommands and
           not results.collectingShortcuts
        {
            // The folders read lately answer at once, before the index reports its matches.
            .addFolderHistorySection(results, limit)
            let denied = me.workspace and me.workspace.canRestartForNtfs() ? deniedFileIndexVolume() : String{}
            .describeIndexedFiles(results, denied)
            return
        }

        .addFileSection(results, texts.ui_Recent, .historyWindow().recent.toSlice(), limit, remember: true)
        if not .acceptsViewCommands()
        {
            return
        }

        if .siblingsDirty
        {
            .rebuildSiblings()
        }

        .addFileSection(results, texts.lens_InFolder, .siblings.toSlice(), limit, remember: false)
        .addFolderHistorySection(results, limit)
    }

    // Offers the folders read lately whose name matches, each returning to the last file read in it.
    private mtd addFolderHistorySection(results: *Lens.Results, limit: u64)
    {
        if not .acceptsViewCommands()
        {
            return
        }

        var section: maybe *Lens.Section
        for one in .folderHistory
        {
            if section and section.entries.count >= limit
            {
                break
            }

            let folder = one.folder.toString()
            let name   = Path.fileName(folder) orelse folder
            var found  = Lens.match(results.folded, name)
            if not found.matched
            {
                continue
            }

            if not section
            {
                section = results.addSection(appStrings().ui_FolderHistory)
            }

            with let entry = section.addEntry(name, #move found)
            {
                .glyph      = me.theme().folderGlyph(folder, me.themeMetrics().menuPopup_IconSize)
                .detail     = folder
                .monoDetail = true
                let exploring = me.isExploring()
                .id = exploring ? ViewerCommands.Explore : ViewerCommands.Open
                .arguments.add(Format.toString("path: %", exploring ? folder : one.file.toString()))
                .openMenu = func|window = me|(row, point) { window.showLensPathActions(row.detail, point) }
            }
        }
    }

    mtd describeIndexedFiles(results: *Lens.Results, denied: string)
    {
        let texts  = appStrings()
        let search = ref .fileLensSearch
        search.request(me, results.query)

        // Filter the previous answer against the current input while the full search runs.
        let query   = FileSearchQuery.create(results.query)
        let current = search.resultsQuery == results.query
        let count   = current ? cast(u32, Math.min(search.results.count, Swag.U32.Max)) : 0_u32
        if denied.count
        {
            results.setNotice(Format.toString(texts.lens_FileIndexDenied, denied), texts.lens_RestartForIndex, IndexRestartCommand)
        }

        var matches: maybe *Lens.Section
        for ref item in search.page where current or query.matches(item.path, item.directory)
        {
            if not matches
            {
                matches = results.addSection(texts.lens_IndexedFiles, count)
            }

            let name  = Path.fileName(item.path) orelse item.path.toString()
            let entry = matches.addEntry(name, query.describe(name))
            entry.id         = item.directory ? ViewerCommands.Explore : ViewerCommands.Open
            entry.pathDetail = true
            .describeFileResult(entry, item.path, item.directory)
        }

        if matches
        {
            if current
            {
                results.setPaging(search.pageOffset, LensFilesAlone, search.results.count, func|search|(offset) { search.showPage(offset) })
            }

            return
        }

        let available = hasPublishedFileIndex()
        if available and search.load.started
        {
            results.markPending()
            return
        }

        let message = available ? texts.lens_NoIndexedMatches :
                      (search.warming or search.load.started) ? texts.lens_LoadingIndex : texts.lens_NoFileIndex
        let section = results.addSection(texts.lens_IndexedFiles)
        section.addEntry(message, Lens.Match{matched: true}).disabled = true
    }

    // Adds the files of `files` whose name answers the query of `results` as one section of the lens.
    private mtd addFileSection(results: *Lens.Results, label: string, files: [..] const String, limit: u64, remember: bool)
    {
        var section: maybe *Lens.Section
        for one in files
        {
            if section and section.entries.count >= limit
            {
                break
            }

            let file = one.toString()
            if file == .currentFile.toString()
            {
                continue
            }

            let name  = Path.fileName(file) orelse file
            var found = Lens.match(results.folded, name)
            if not found.matched
            {
                continue
            }

            if not section
            {
                section = results.addSection(label)
            }

            let entry = section.addEntry(name, #move found)
            entry.id = remember ? ViewerCommands.Open : ViewerCommands.OpenSibling
            .describeFileResult(entry, file, false)
        }
    }

    private mtd describeFileResult(entry: *Lens.Entry, path: string, directory: bool)
    {
        entry.detail     = Path.directoryName(path) orelse ""
        entry.monoDetail = true
        entry.glyph      = .theme().fileGlyph(directory ? path : entry.title.toString(), directory, .themeMetrics().menuPopup_IconSize)
        entry.arguments.add(Format.toString("path: %", path))
        entry.openMenu = func|window = me|(row, point)
        {
            var options: PathOptions
            let arguments = CommandLine.argumentViews(row.arguments.toSlice())
            catch
            {
                discard try Commands.parse(ref options, arguments.toSlice())
                window.showLensPathActions(options.path, point)
            }
        }
    }

    // The last document still hosts the shared lens and title controls when the grid has focus.
    // Only commands with a window or scene target can run in that state.
    mtd needsSelectedCell(id: WndId)->bool
    {
        switch id
        {
        case ViewerCommands.Open, ViewerCommands.OpenPlace, ViewerCommands.Places,
             ViewerCommands.Explore, ViewerCommands.Lens, ViewerCommands.About, ViewerCommands.Quit,
             ViewerCommands.FullScreen, ViewerCommands.Dismiss, ViewerCommands.GeneralOptions,
             ViewerCommands.ClearHistory, ViewerCommands.OnlineMovies, ViewerCommands.OnlineMusic:
            return false

        case ViewerCommands.Information:
            return not (.workspace?.wantsComparisonSheet() orelse false)

        case SceneCommands.Beside, SceneCommands.CompareWith,
             SceneCommands.CompareSelection, SceneCommands.Maximize,
             SceneCommands.Layouts[0], MediaCommands.Solo, MediaCommands.AlignHere,
             MediaCommands.Times[2], ComparisonCommands.ZoomIn, ComparisonCommands.ZoomOut:
            return true

        default:
            return Utf8.startsWith(id, "scope.") and
                   not Utf8.startsWith(id, "scope.scene.") and
                   not Utf8.startsWith(id, "scope.compare.")
        }
    }

    // Describes one command of the window for the lens and every other presenter: its name, its
    // glyph, and whether it applies, is available and is in force now.
    mtd computeCommandState(evt: *CommandStateEvent)->bool
    {
        if .computeLocationCommand(evt)
        {
            return true
        }

        let unavailable = not .acceptsViewCommands() and .needsSelectedCell(evt.id)
        defer
        {
            if unavailable and evt.accepted
            {
                evt.disabled = true
                evt.updatedFields.add(.Disabled)
            }
        }

        if .computeSceneCommand(evt) or .computeComparisonCommand(evt) or .computeMediaCommand(evt)
        {
            return true
        }

        let texts           = appStrings()
        let hasFile         = not .currentFile.isEmpty()
        let browsing        = .isExploring()
        let places          = browsing and .explorer!.showingPlaces()
        let exploring       = browsing and not places
        let archiveEntry    = exploring and .explorer!.hasArchiveEntry(.explorer.selected)
        let archiveExternal = archiveEntry and .explorer!.archiveEntryCanOpenExternally(.explorer.selected)
        let compare         = .lineComparison() != null
        let search          = compare or (.activeChoiceIndex < .instances.count and .instances[.activeChoiceIndex].revealMatch != null)
        let canFilter       = not compare and
                              .activeChoiceIndex < .instances.count and
                              .instances[.activeChoiceIndex].filterSearch != null

        var name:     string = ""
        var owned:    String     // Keeps a name the command composes alive until it is read.
        var icon:     Icon
        var hidden:   bool
        var disabled: bool
        var toggle:   bool
        var checked:  bool
        switch evt.id
        {
        case ViewerCommands.Lens:
            return false

        case ViewerCommands.Information:
            let comparison = .workspace?.wantsComparisonSheet() orelse false
            name     = comparison ? texts.scene_ComparisonSheet : texts.cmd_Information
            icon     = .commandGlyph(.Information)
            disabled = not hasFile and not exploring
            toggle   = true
            checked  = .informationOpen()

        case ViewerCommands.CopyFileFacts:
            name   = texts.cmd_CopyFileFacts
            icon   = .commandGlyph(.Copy)
            hidden = not .information.copyableFileFacts().available

        case ViewerCommands.ComputeSha256:
            name     = texts.cmd_ComputeSha256
            icon     = .commandGlyph(.Histogram)
            hidden   = not .information.canComputeDigest()
            disabled = .information.digest.load.started

        case ViewerCommands.CancelSha256:
            name   = texts.cmd_CancelSha256
            icon   = .commandGlyph(.Stop)
            hidden = not .information.digestMatchesFile() or not .information.digest.load.started

        case ViewerCommands.CopySha256:
            name   = texts.cmd_CopySha256
            icon   = .commandGlyph(.Copy)
            hidden = not .information.digestMatchesFile() or .information.digest.value.text.isEmpty()

        case ViewerCommands.GeneralOptions:
            name = texts.ui_GeneralOptions
            icon = .commandGlyph(.Settings)

        case ViewerCommands.About:
            name = Gui.strings().appearance_About
            icon = .commandGlyph(.About)

        case ViewerCommands.Quit:
            name = texts.cmd_Quit
            icon = .commandGlyph(.Quit)

        case ViewerCommands.Open, ViewerCommands.OpenSibling:
            evt.argumentHelp     = "Use path: with a file path. With no arguments, scope.open opens the file picker."
            evt.argumentType     = PathOptions
            evt.argumentRequired = evt.id == ViewerCommands.OpenSibling
            name                 = texts.cmd_Open
            icon                 = .commandGlyph(.OpenFile)

        case ViewerCommands.ChooseViewer:
            evt.argumentHelp     = "Use viewer: with one of the viewer keys shown for the current file."
            evt.argumentType     = ViewerOptions
            evt.argumentRequired = true
            name                 = texts.lens_ViewAs
            icon                 = .commandGlyph(.Duplicate)
            disabled             = not hasFile and not (exploring and .explorer and .explorer.listing.isArchive)

        case ViewerCommands.RevealOffset:
            evt.argumentHelp     = "Use offset: and optional length: in bytes in the active file."
            evt.argumentType     = OffsetOptions
            evt.argumentRequired = true
            name                 = texts.cmd_GoToLine
            icon                 = .commandGlyph(.GoTo)
            disabled             = not search or compare

        case ViewerCommands.Explore:
            evt.argumentHelp = "Use path: with an existing folder. With no arguments, Scope opens the current file's folder or the folder picker."
            evt.argumentType = PathOptions
            name             = texts.cmd_Explore
            icon             = .commandGlyph(.ExploreFolder)

        case ViewerCommands.ReturnToExplorer:
            name     = texts.cmd_ReturnToExplorer
            icon     = .commandGlyph(.ChevronLeft)
            hidden   = not .canReturnToExplorer()
            evt.help = texts.help_ReturnToExplorer

        case ViewerCommands.Close:
            let empty = .home != null and (.workspace?.isEmptyView(me) orelse false)
            let whole = empty or (.workspace?.scene()?.compared orelse false)
            name   = whole ? texts.scene_CloseView : browsing ? texts.ui_CloseFolder : texts.ui_CloseFile
            icon   = .commandGlyph(.WndClose)
            hidden = not empty and not hasFile and not browsing and not .isLocationViewer() and not (.workspace and .workspace.vacancy == me)

        case ViewerCommands.Dismiss:
            name     = Gui.strings().dlg_Close
            disabled = not .informationFloats() and
                       not (.searchShown and not .isExploring()) and
                       not (.workspace?.scene()?.maximized orelse false) and
                       not .fullScreen

        case ViewerCommands.Reload:
            name   = texts.cmd_Reload
            icon   = .commandGlyph(.Update)
            hidden = (not hasFile and not .isLocationViewer()) or exploring

        case ViewerCommands.Print:
            name     = Gui.strings().print_Command
            icon     = .commandGlyph(.File)
            hidden   = not hasFile or exploring
            disabled = .printView() == null

        case ViewerCommands.PreviousFile:
            name     = texts.cmd_PreviousFile
            icon     = .commandGlyph(.ChevronLeft)
            disabled = not .fileSequence().canStep(-1)
            hidden   = not hasFile or exploring

        case ViewerCommands.NextFile:
            name     = texts.cmd_NextFile
            icon     = .commandGlyph(.ChevronRight)
            disabled = not .fileSequence().canStep(1)
            hidden   = not hasFile or exploring

        case ViewerCommands.OpenLink:
            name                 = texts.cmd_OpenLink
            icon                 = .commandGlyph(.OpenExternal)
            hidden               = not hasFile or exploring
            evt.argumentHelp     = "Use url: with the web address from the document, or path: with a file and an optional section."
            evt.argumentType     = LinkOptions
            evt.argumentRequired = true

        case ViewerCommands.ExploreContents:
            let returns = .exploredDocument().count != 0
            name     = returns ? texts.cmd_ReadDocument : texts.cmd_ExploreContents
            icon     = .commandGlyph(pathActionGlyph(evt.id))
            hidden   = not returns and Viewers.Archive.contentsKind(.contentsTarget()) == .None
            evt.help = returns ? texts.help_ReadDocument : texts.help_ExploreContents

        case ViewerCommands.OpenDefault:
            name   = texts.ui_MenuOpenDefault
            icon   = .commandGlyph(pathActionGlyph(evt.id))
            hidden = .fileActionPath().count == 0 and not archiveExternal

        case ViewerCommands.OpenWith:
            name   = texts.ui_MenuOpenWith
            icon   = .commandGlyph(pathActionGlyph(evt.id))
            hidden = .fileActionPath().count == 0 and not archiveExternal

        case ViewerCommands.Locate:
            name   = archiveEntry ? texts.explore_RevealArchive : texts.ui_MenuLocate
            icon   = .commandGlyph(pathActionGlyph(archiveEntry ? ViewerCommands.RevealArchive : evt.id))
            hidden = .fileActionPath().count == 0 and not archiveEntry

        case ViewerCommands.CopyPath:
            name   = texts.ui_MenuCopyPath
            icon   = .commandGlyph(pathActionGlyph(evt.id))
            hidden = .fileActionPath().count == 0 and not archiveEntry

        case ViewerCommands.CopyName:
            name   = texts.ui_MenuCopyName
            icon   = .commandGlyph(pathActionGlyph(evt.id))
            hidden = .fileActionPath().count == 0 and not archiveEntry

        case ViewerCommands.Forget:
            name   = texts.ui_MenuForget
            icon   = .commandGlyph(.Remove)
            hidden = not hasFile or not .historyWindow().recent.contains(.currentFile)

        case ViewerCommands.SameKind:
            name    = texts.ui_SameKind
            icon    = .commandGlyph(.Filter)
            toggle  = true
            checked = .folderSameKind
            hidden  = exploring

        case ViewerCommands.ClearHistory:
            name     = texts.cmd_ClearHistory
            icon     = .commandGlyph(.RemoveAll)
            disabled = .historyWindow().recent.isEmpty() and .historyWindow().viewerRecent.isEmpty()

        case ViewerCommands.ViewerRecent:
            name    = texts.cmd_ViewerRecent
            icon    = .commandGlyph(.History)
            hidden  = .recentViewerKey().count == 0
            toggle  = true
            checked = not .recentKey.isEmpty()

        case ViewerCommands.OpenViewerRecent:
            name                 = texts.cmd_OpenViewerRecent
            icon                 = .commandGlyph(.History)
            evt.argumentHelp     = texts.help_OpenViewerRecentArgument
            evt.argumentType     = PathOptions
            evt.argumentRequired = true
            hidden               = .recentViewerKey().count == 0
            disabled             = .recentViewerPrivate()

        case ViewerCommands.ClearViewerRecent:
            name     = texts.cmd_ClearViewerRecent
            icon     = .commandGlyph(.RemoveAll)
            hidden   = .recentViewerKey().count == 0
            disabled = .recentViewerPrivate()

        case ViewerCommands.KeepViewerRecent:
            name             = texts.cmd_KeepViewerRecent
            icon             = .commandGlyph(.Save)
            hidden           = .recentViewerKey().count == 0
            disabled         = .recentViewerPrivate()
            evt.argumentHelp = texts.help_KeepViewerRecentArgument
            evt.argumentType = RecentRetentionOptions
            toggle           = true
            checked          = .historyWindow().keepViewerRecent

        case ViewerCommands.Find:
            name   = exploring ? texts.cmd_FilterFiles : texts.cmd_Find
            icon   = .commandGlyph(.Search)
            hidden = not search and (not exploring or .explorer!.treeMode)

        case ViewerCommands.GoToLine:
            evt.argumentHelp = "Use position: with line or line:column, both starting at one. With no arguments, Scope opens the line-search lens."
            evt.argumentType = Viewer.PositionOptions
            name             = texts.cmd_GoToLine
            icon             = .commandGlyph(.GoTo)
            hidden           = not .canGoToLine()

        case ViewerCommands.FindNext:
            name     = texts.cmd_FindNext
            icon     = .commandGlyph(.SearchNext)
            hidden   = not search
            disabled = .searchMatches.isEmpty()

        case ViewerCommands.FindPrevious:
            name     = texts.cmd_FindPrevious
            icon     = .commandGlyph(.SearchPrevious)
            hidden   = not search
            disabled = .searchMatches.isEmpty()

        case ViewerCommands.SearchResults:
            name    = texts.cmd_SearchResults
            icon    = .commandGlyph(.Search)
            checked = .searchResults.isLocallyVisible() and not .searchResults.projected
            hidden  = not checked and not .canOpenSearchResults()
            toggle  = true

        case ViewerCommands.SearchMatch:
            evt.argumentHelp     = "Use match: with the one-based match number in the current search results."
            evt.argumentType     = SearchMatchOptions
            evt.argumentRequired = true
            name                 = texts.cmd_GoToSearchMatch
            icon                 = .commandGlyph(.GoTo)
            disabled             = not .canOpenSearchResults()

        case ViewerSearchResults.ContextCommand:
            evt.argumentHelp = "Use radius: with 12, 24 or 48 characters per side."
            evt.argumentType = SearchContextOptions
            name             = .searchResults.isContextExpanded() ? texts.ui_HideSearchResultContext : texts.ui_ShowSearchResultContext
            icon             = .commandGlyph(.Information)
            hidden           = not .searchResults.canShowContext()

        case ViewerCommands.SearchProjection:
            name    = texts.cmd_SearchProjection
            icon    = .commandGlyph(.Search)
            checked = .searchResults.projected
            hidden  = not checked and not .canProjectSearchResults()
            toggle  = true

        case ViewerCommands.SearchMode:
            name    = texts.ui_SearchMode
            icon    = .commandGlyph(.Search)
            hidden  = not search or not canFilter
            toggle  = true
            checked = not .searchFilterMode

        case ViewerCommands.FilterMode:
            name    = texts.ui_FilterMode
            icon    = .commandGlyph(.Filter)
            hidden  = not search or not canFilter
            toggle  = true
            checked = .searchFilterMode

        case ViewerCommands.MatchCase:
            name    = texts.ui_SearchMatchCase
            icon    = .commandGlyph(.MatchCase)
            hidden  = not search
            toggle  = true
            checked = .searchMatchCaseOption

        case ViewerCommands.WholeWord:
            name    = texts.ui_SearchWholeWord
            icon    = .commandGlyph(.MatchWholeWord)
            hidden  = not search
            toggle  = true
            checked = .searchWholeWordOption

        case ViewerCommands.RegularExpression:
            name    = texts.ui_SearchRegularExpression
            icon    = .commandGlyph(.RegularExpression)
            hidden  = not search
            toggle  = true
            checked = .searchRegexOption

        case ViewerCommands.FullScreen:
            name    = texts.cmd_FullScreen
            icon    = .commandGlyph(.FullScreen)
            toggle  = true
            checked = .fullScreen

        case ViewerCommands.Outline:
            name   = outlineTitle()
            icon   = .scopeIcon(.DocumentOutline)
            hidden = true
            toggle = true
            if .currentSidePanelButton and .currentSidePanelButton.id == OutlineToggleId
            {
                name    = .currentSidePanelButton.toolTip
                hidden  = false
                checked = .currentSidePanelButton.isChecked
            }

        case OutlineHeadingCommand:
            evt.argumentHelp     = "Use a heading's target: value from the active document outline."
            evt.argumentType     = OutlineHeadingOptions
            evt.argumentRequired = true
            let outline = .activeDocumentOutline()
            name   = outlineTitle()
            icon   = .commandGlyph(.GoTo)
            hidden = not outline or outline.headings.isEmpty()

        case ViewerCommands.SidePanel:
            hidden = .currentSidePanelButton == null
            if .currentSidePanelButton
            {
                name    = .currentSidePanelButton.toolTip
                icon    = .commandGlyph(.Information)
                hidden  = .currentSidePanelButton.id == OutlineToggleId
                toggle  = true
                checked = .currentSidePanelButton.isChecked
            }

        case ViewerCommands.PlayOnce:
            name    = texts.ui_PlayOnce
            icon    = .commandGlyph(.Play)
            toggle  = true
            checked = .playMode == .Once

        case ViewerCommands.PlayRepeat:
            name    = texts.ui_PlayRepeat
            icon    = .commandGlyph(.RepeatOne)
            toggle  = true
            checked = .playMode == .Repeat

        case ViewerCommands.PlayFolder:
            name    = texts.ui_PlayFolder
            icon    = .commandGlyph(.RepeatAll)
            toggle  = true
            checked = .playMode == .Folder

        case ViewerCommands.PlayShuffle:
            name    = texts.ui_PlayShuffle
            icon    = .commandGlyph(.Shuffle)
            toggle  = true
            checked = .playMode == .Shuffle

        case ViewerCommands.Back:
            name     = texts.explore_Back
            icon     = .commandGlyph(.ChevronLeft)
            hidden   = not browsing
            disabled = browsing and not .explorer!.history.canGoBack()

        case ViewerCommands.Forward:
            name     = texts.explore_Forward
            icon     = .commandGlyph(.ChevronRight)
            hidden   = not browsing
            disabled = browsing and not .explorer!.history.canGoForward()

        case ViewerCommands.DocumentBack, ViewerCommands.DocumentForward:
            let back = evt.id == ViewerCommands.DocumentBack
            name         = back ? texts.cmd_DocumentBack : texts.cmd_DocumentForward
            icon         = .commandGlyph(back ? .ChevronLeft : .ChevronRight)
            hidden       = not hasFile or browsing
            disabled     = not .canStepReading(back ? -1 : 1)
            evt.shortcut = .keyShortcutName(back ? ViewerCommands.Back : ViewerCommands.Forward)
            evt.updatedFields.add(.Shortcut)
            if disabled
            {
                evt.reason = back ? texts.lens_NoEarlierPlace : texts.lens_NoLaterPlace
                evt.updatedFields.add(.Reason)
            }

        case ViewerCommands.Up:
            name     = texts.explore_Up
            icon     = .commandGlyph(.ParentFolder)
            hidden   = not browsing
            disabled = browsing and not .explorer!.canGoUp()

        case ViewerCommands.Refresh:
            name   = texts.explore_Refresh
            icon   = .commandGlyph(.Update)
            hidden = not browsing

        case ViewerCommands.SearchBelow:
            evt.argumentHelp = "Use query: with the names and facts to look for, or omit it to keep the query in force."
            evt.argumentType = QueryOptions
            name             = texts.explore_SearchBelow
            icon             = .commandGlyph(.Search)
            hidden           = not exploring or not .explorer!.canSearchBelow()
            toggle           = true
            checked          = exploring and .explorer!.search.below

        case ViewerCommands.SearchFolder:
            name    = texts.explore_SearchFolder
            icon    = .commandGlyph(.Folder)
            hidden  = not exploring or not .explorer!.canSearchBelow()
            toggle  = true
            checked = exploring and not .explorer!.search.below

        case ViewerCommands.StopSearch:
            name     = texts.explore_StopSearch
            icon     = .commandGlyph(.WndClose)
            hidden   = not exploring
            disabled = not exploring or not .explorer!.search.running

        case ViewerCommands.SkippedPlaces:
            name     = texts.explore_SkippedPlaces
            icon     = .commandGlyph(.Information)
            hidden   = not exploring
            disabled = not exploring or not .explorer!.search.active or .explorer!.search.progress.skipped == 0

        case ViewerCommands.ShowInItsFolder:
            evt.argumentHelp = "Use path: with a file or folder, or omit it to use the chosen search result."
            evt.argumentType = PathOptions
            name             = texts.explore_ShowInItsFolder
            icon             = .commandGlyph(.ParentFolder)
            hidden           = not exploring
            disabled         = not exploring or
                               not .explorer!.search.active or
                               .explorer!.selected >= .explorer.entries.count

        case ViewerCommands.ClearFilter:
            name     = texts.explore_ClearFilters
            icon     = .commandGlyph(.RemoveAll)
            hidden   = not exploring
            disabled = not exploring or (.explorer!.filter.text().count == 0 and not .explorer.hasKindFilter())

        case ViewerCommands.RemoveCriterion:
            evt.argumentHelp = "Use criterion: with one criterion as the query writes it, such as ext:md, or omit it to remove the last one."
            evt.argumentType = CriterionOptions
            name             = texts.explore_RemoveCriterion
            icon             = .commandGlyph(.Remove)
            hidden           = not exploring
            disabled         = not exploring or .explorer!.filter.text().count == 0

        case ViewerCommands.HiddenItems:
            name    = texts.explore_HiddenItems
            icon    = .commandGlyph(.Eye)
            hidden  = not browsing
            toggle  = true
            checked = .showHiddenItems

        case ViewerCommands.ClearCaches:
            name     = texts.cmd_ClearCaches
            icon     = .commandGlyph(.RemoveAll)
            hidden   = not exploring
            disabled = not exploring or .explorer!.clearingCaches

        case ViewerCommands.PinFolder:
            let eligible = .canPinCurrentFolder()
            let pinned   = eligible and .isFolderPinned(.explorer!.listing.path)
            name             = pinned ? texts.explore_UnpinFolder : texts.explore_PinFolder
            icon             = .commandGlyph(pinned ? .StarFilled : .Star)
            hidden           = not eligible
            evt.argumentHelp = "Use path: with a folder to toggle its pin, or omit it to use the current folder."
            evt.argumentType = PathOptions
            checked          = pinned
            toggle           = true

        case ViewerCommands.MovePinUp, ViewerCommands.MovePinDown:
            let up = evt.id == ViewerCommands.MovePinUp
            name                 = up ? texts.explore_MovePinUp : texts.explore_MovePinDown
            icon                 = .commandGlyph(up ? .ChevronUp : .ChevronDown)
            disabled             = .historyWindow().pinnedFolders.count < 2
            evt.argumentHelp     = "Use path: with a pinned folder."
            evt.argumentType     = PathOptions
            evt.argumentRequired = true

        case ViewerCommands.EditLocation:
            name   = texts.cmd_EditLocation
            icon   = .commandGlyph(.Edit)
            hidden = not browsing

        case ViewerCommands.ChooseFolder:
            owned  = Format.toString("%…", Gui.strings().fileDlg_TitleSelectFolder)
            name   = owned
            icon   = .commandGlyph(.Folder)
            hidden = not browsing and not hasFile

        case ViewerCommands.Places:
            name   = texts.home_Places
            icon   = .commandGlyph(.PlacePin)
            hidden = places

        case ViewerCommands.FolderTree:
            name     = texts.explore_FolderTree
            icon     = .scopeIcon(.LinkedExplorer)
            hidden   = not browsing or not (.workspace?.canToggleFolderTree(me) orelse false)
            checked  = not hidden and .workspace!.folderTreeWindow() != null
            toggle   = true
            evt.help = texts.help_FolderTree

        case ViewerCommands.CollapseAll:
            let tree = .placesTree()
            name     = texts.explore_CollapseAll
            icon     = .commandGlyph(.ChevronRight)
            hidden   = not tree
            disabled = not tree or not tree.hasOpenBranch()

        case ViewerCommands.ViewAs:
            name     = texts.cmd_ViewerMenu
            icon     = .commandGlyph(.Duplicate)
            hidden   = not .offersViewerChoice()
            disabled = not .acceptsViewCommands()

        case ViewerCommands.TreeFiles:
            let tree = .placesTree()
            name    = texts.explore_TreeFiles
            icon    = .commandGlyph(.File)
            hidden  = not tree
            toggle  = true
            checked = tree and tree.isShowingFiles()

        case ViewerCommands.MovePinTo:
            name                 = texts.explore_MovePinTo
            icon                 = .commandGlyph(.ChevronRight)
            disabled             = .historyWindow().pinnedFolders.count < 2
            evt.argumentHelp     = "Use path: with a pinned folder and position: with its new place, from 1."
            evt.argumentType     = PinPlaceOptions
            evt.argumentRequired = true

        case ViewerCommands.ToggleSection:
            name                 = texts.explore_ToggleSection
            icon                 = .commandGlyph(.ChevronDown)
            hidden               = not .placesTree()
            evt.argumentHelp     = "Use section: with Pinned, Folders, Drives or Recent."
            evt.argumentType     = PlaceSectionOptions
            evt.argumentRequired = true

        case ViewerCommands.TreeMode:
            let tree = browsing and .explorer!.treeMode
            name     = tree ? texts.explore_FlatMode : texts.explore_TreeMode
            icon     = .explorerModeIcon(tree ? .Names : .Tree)
            hidden   = not browsing
            evt.help = texts.help_TreeMode

        case ViewerCommands.OpenPlace:
            name                 = texts.home_Places
            icon                 = .commandGlyph(.PlacePin)
            evt.argumentHelp     = "Use path: with a folder."
            evt.argumentType     = PathOptions
            evt.argumentRequired = true

        case ViewerCommands.CopyLocation:
            name   = texts.explore_CopyLocation
            icon   = .commandGlyph(pathActionGlyph(evt.id))
            hidden = not exploring or .explorer!.listing.path.isEmpty()

        case ViewerCommands.OpenSystemFolder:
            name   = texts.explore_OpenSystemFolder
            icon   = .commandGlyph(pathActionGlyph(evt.id))
            hidden = not exploring or .explorer!.listing.isArchive or .explorer!.listing.path.isEmpty()

        case ViewerCommands.RevealArchive:
            name   = texts.explore_RevealArchive
            icon   = .commandGlyph(pathActionGlyph(evt.id))
            hidden = not exploring or .explorer!.nativeArchivePath().count == 0

        case ViewerCommands.SortName, ViewerCommands.SortType, ViewerCommands.SortSize,
             ViewerCommands.SortModified, ViewerCommands.SortPacked,
             ViewerCommands.SortMethod, ViewerCommands.SortPermissions:
            let column = sortColumnOf(evt.id)
            name    = sortCommandName(column)
            icon    = .commandGlyph(.Sort)
            hidden  = not exploring or (archiveColumnOnly(column) and not .explorer!.listing.isArchive)
            toggle  = true
            checked = exploring and .explorer!.sortColumn == column
            evt.renderingHint.add(.ExclusiveGroup)
            evt.updatedFields.add(.RenderingHint)

        case ViewerCommands.SortAscending, ViewerCommands.SortDescending:
            let descending = evt.id == ViewerCommands.SortDescending
            name    = descending ? texts.cmd_SortDescending : texts.cmd_SortAscending
            icon    = .commandGlyph(descending ? .ChevronDown : .ChevronUp)
            hidden  = not exploring
            toggle  = true
            checked = exploring and .explorer!.descending == descending

        case ViewerCommands.OnlineMovies:
            name    = texts.explore_OnlineMovies
            icon    = .commandGlyph(.FileVideo)
            hidden  = not exploring and .currentFile.isEmpty()
            toggle  = true
            checked = .onlineMovies

        case ViewerCommands.OnlineMusic:
            name    = texts.explore_OnlineMusic
            icon    = .commandGlyph(.FileAudio)
            hidden  = not exploring and .currentFile.isEmpty()
            toggle  = true
            checked = .onlineMusic

        case ViewerCommands.OpenChosen:
            owned    = exploring ? .explorer!.openActionName() : String.from(texts.cmd_OpenChosen)
            name     = owned
            icon     = .commandGlyph(.OpenFile)
            hidden   = not exploring
            disabled = not exploring or .explorer!.selected >= .explorer.entries.count

        case ViewerCommands.TestArchive:
            name     = Viewers.Archive.texts().cmd_TestArchive
            icon     = .commandGlyph(.Search)
            hidden   = not exploring or not .explorer!.listing.archive.hasZipDirectory
            disabled = hidden or .explorer!.verification.started or .explorer!.load.started

        case ViewerCommands.CancelArchiveTest:
            name     = Viewers.Archive.texts().cmd_CancelArchiveTest
            icon     = .commandGlyph(.Stop)
            hidden   = not exploring or not .explorer!.verification.started
            disabled = hidden or .explorer!.verification.task.isCancelled()

        case ViewerCommands.ExtractAll:
            name   = texts.cmd_ExtractAll
            icon   = .commandGlyph(.Download)
            hidden = not exploring or
                     not .explorer!.listing.isArchive or
                     .explorer!.listing.archive.isDebian()
            disabled = hidden or .explorer!.extraction.started

        case ViewerCommands.ExtractChosen:
            name   = texts.cmd_Extract
            icon   = .commandGlyph(.Download)
            hidden = not exploring or
                     not .explorer!.listing.isArchive or
                     .explorer!.listing.archive.isDebian()
            disabled = hidden or
                       .explorer!.extraction.started or
                       .explorer!.selected >= .explorer.entries.count or
                       .explorer!.entries[.explorer.selected].archiveLink

        case ViewerCommands.AlbumPlay, ViewerCommands.AlbumShuffle:
            name     = evt.id == ViewerCommands.AlbumPlay ? texts.explore_Play : texts.explore_Shuffle
            icon     = .commandGlyph(evt.id == ViewerCommands.AlbumPlay ? .Play : .Shuffle)
            hidden   = not exploring or .explorer!.grid.board != .Album
            disabled = hidden or .explorer!.shown.isEmpty()

        case ViewerCommands.ChooseMusic:
            name     = texts.explore_ChooseMusic
            icon     = .commandGlyph(.AudioTracks)
            hidden   = not exploring
            disabled = not exploring or not .explorer!.canChooseMusic()

        case ViewerCommands.ThumbnailCaptions:
            name    = texts.explore_ShowTileCaption
            icon    = .scopeIcon(.Captions)
            hidden  = not exploring or not .explorer!.isThumbnailView() or .explorer!.grid.board == .Album
            toggle  = true
            checked = exploring and .explorer!.showTileCaption

        case ViewerCommands.ColumnsFit, ViewerCommands.ColumnsReset:
            let reset = evt.id == ViewerCommands.ColumnsReset
            name   = reset ? texts.explore_ResetColumns : texts.explore_FitColumns
            icon   = .commandGlyph(reset ? .Update : .Settings)
            hidden = not exploring or not .explorer!.resizesColumns()

        default:
            for id, index in ViewerCommands.Columns where evt.id == id
            {
                let column = ExplorerColumnValues[index + 1]
                name    = explorerColumnTitle(column)
                hidden  = not exploring or not .explorer!.showsColumns()
                toggle  = true
                checked = exploring and .explorer!.columns.has(column)
            }

            for id, index in ViewerCommands.Modes where evt.id == id
            {
                let names = [texts.explore_Names, texts.explore_Details, texts.explore_Small, texts.explore_Medium,
                             texts.explore_Large, texts.explore_Auto]
                name    = names[index]
                icon    = .explorerModeIcon(ExplorerModeValues[index])
                hidden  = not exploring
                toggle  = true
                checked = exploring and
                          not .explorer!.treeMode and
                          .explorer!.modeChoice == ExplorerModeValues[index]
                evt.renderingHint.add(.ExclusiveGroup)
                evt.updatedFields.add(.RenderingHint)
            }

            for id, index in ViewerCommands.KindFilters where evt.id == id
            {
                let names = [texts.explore_FilterAll, texts.explore_FilterVideos, texts.explore_FilterImages,
                             texts.explore_FilterAudio, texts.explore_FilterDocuments, texts.explore_FilterSubtitles,
                             texts.explore_FilterArchives, texts.explore_FilterFolders]
                name    = names[index]
                icon    = .commandGlyph(kindFilterIcon(ExplorerKindFilterValues[index]))
                hidden  = not exploring
                toggle  = true
                checked = exploring and .explorer!.isKindFilterEnabled(ExplorerKindFilterValues[index])
            }

            for id, index in ViewerCommands.Boards where evt.id == id
            {
                let names = [texts.board_Automatic, texts.board_Grid, texts.board_Posters,
                             texts.board_Covers]
                let icons = [ThemeIcons.Folder, ThemeIcons.ExploreFolder, ThemeIcons.FileVideo,
                             ThemeIcons.FileAudio]
                name    = names[index]
                icon    = .commandGlyph(icons[index])
                hidden  = not exploring or not .explorer!.isThumbnailView() or .explorer!.listing.isArchive
                toggle  = true
                checked = exploring and
                          (index == 0 ? not .explorer!.forced :
                           (.explorer!.forced and cast(u64, .explorer.forcedBoard) == index - 1))
                evt.renderingHint.add(.ExclusiveGroup)
                evt.updatedFields.add(.RenderingHint)
            }

            for id, index in ViewerCommands.Artwork where evt.id == id
            {
                let names = [texts.artwork_Online, texts.artwork_Local]
                let icons = [ThemeIcons.Link, ThemeIcons.FileImage]
                name    = names[index]
                icon    = .commandGlyph(icons[index])
                hidden  = not exploring or not .explorer!.showsMedia()
                toggle  = true
                checked = exploring and cast(u64, .explorer!.artworkSource) == index
                evt.renderingHint.add(.ExclusiveGroup)
                evt.updatedFields.add(.RenderingHint)
            }

            if not name.count
            {
                return false
            }
        }

        evt.name = name
        evt.updatedFields.add(.Name)
        if evt.id == ViewerCommands.Back or
           evt.id == ViewerCommands.Forward or
           evt.id == ViewerCommands.Up or
           evt.id == ViewerCommands.Refresh or
           evt.id == ViewerCommands.Find or
           evt.id == ViewerCommands.Information
        {
            evt.toolTip = name
            evt.updatedFields.add(.ToolTip)
        }

        if icon.isValid()
        {
            evt.icon = icon
            evt.updatedFields.add(.Icon)
        }

        if hidden
        {
            evt.hidden = true
            evt.updatedFields.add(.Hidden)
        }

        evt.disabled = disabled
        evt.updatedFields.add(.Disabled)

        if toggle
        {
            evt.checked = checked
            evt.updatedFields.add(.Checked)
        }

        if evt.id == ViewerCommands.Forget or evt.id == ViewerCommands.ClearHistory
        {
            evt.renderingHint |= .Critical
            evt.updatedFields.add(.RenderingHint)
        }

        evt.accepted = true
        return true
    }

    mtd explorerModeIcon(mode: ExplorerMode)->Icon
    {
        switch #complete mode
        {
        case .Auto:    return .commandGlyph(.Grid)
        case .Names:   return .scopeIcon(.Names)
        case .Details: return .scopeIcon(.Details)
        case .Small:   return .commandGlyph(.ZoomOut)
        case .Medium:  return .commandGlyph(.Grid)
        case .Large:   return .commandGlyph(.ZoomIn)
        case .Tree:    return .commandGlyph(.Outline)
        }
    }

    // Returns `icon` at the size of a glyph leading a row of the lens or a menu.
    private mtd commandGlyph(icon: ThemeIcons)->Icon => .theme().icon(icon, .themeMetrics().menuPopup_IconSize)

    mtd canGoToLine()->bool
    {
        if .lineComparison()
        {
            return true
        }

        if .isExploring() or not .currentView or .activeChoiceIndex >= .choices.count
        {
            return false
        }

        return Slice.contains(["text", "code", "markdown", "table", "subtitle", "xlsx", "ods"], .choices[.activeChoiceIndex].key.toString())
    }

    // Runs a window command against the current selection.
    mtd runCommand(id: WndId, argument: string = "")->bool
    {
        if not .acceptsViewCommands() and
           .needsSelectedCell(id) and
           (id != ViewerCommands.PinFolder or not argument.count)
        {
            return true
        }

        if .runSceneCommand(id, argument) or .runComparisonCommand(id) or .runMediaCommand(id)
        {
            return true
        }

        let hasFile = not .currentFile.isEmpty()
        switch id
        {
        case ViewerCommands.Lens:

            // A row of the viewer may open a menu from one of its floating buttons: they stay on
            // screen while the lens is open.
            .revealViewerBar()
            .lens.open()

        case ViewerCommands.Information:
            .toggleInformation()

        case ViewerCommands.ViewAs:
            if not .offersViewerChoice()
            {
                return false
            }

            .showViewerChoicesMenu()

        case ViewerCommands.CopyFileFacts:
            let facts = .information.copyableFileFacts()
            if facts.available
            {
                Clipboard.setString(facts.clipboardText())
            }

        case ViewerCommands.ComputeSha256:
            .information.startDigest()

        case ViewerCommands.CancelSha256:
            .information.forgetDigest()
            .refreshInformation()

        case ViewerCommands.CopySha256:
            if .information.digestMatchesFile() and not .information.digest.value.text.isEmpty()
            {
                Clipboard.setString(.information.digest.value.text)
            }

        case ViewerCommands.TextLongestLine:
            if .activeChoiceIndex >= .instances.count or .activeChoiceIndex >= .choices.count
            {
                return false
            }

            let instance = ref .instances[.activeChoiceIndex]
            if not instance.view or
               instance.view != .currentView or
               .choices[.activeChoiceIndex].key != Viewers.PlainText.ViewerKey
            {
                return false
            }

            let view = assume cast(*Viewers.PlainText.Panel, instance.view)
            return view.revealLongestLine()

        case ViewerCommands.GeneralOptions:
            .showGeneralOptions()

        case ViewerCommands.About:
            .showAbout()

        case ViewerCommands.Quit:
            .postQuitEvent()

        case ViewerCommands.Open:
            if argument.count
            {
                .openFile(argument)
            }
            else
            {
                .chooseFile()
            }

        case ViewerCommands.OpenSibling:
            if argument.count
            {
                .openFile(argument, remember: false, viewerVisit: true)
            }

        case ViewerCommands.ChooseViewer:
            .chooseViewerByKey(argument)

        case ViewerCommands.RevealOffset:
            let parts = Tokenize.split(argument, cast(u8, ':'), removeEmpty: false)
            if parts.count == 2
            {
                let offset = catch StrConv.toU64(parts[0]) { return true }
                let length = catch StrConv.toU64(parts[1]) { return true }
                .revealLensOffset(offset, length)
            }

        case ViewerCommands.Explore:
            if argument.count
            {
                .openExplorer(argument)
            }
            else if .acceptsViewCommands()
            {
                .exploreFolder()
            }
            else
            {
                let folder = .selectExplorerFolder()
                if not folder.isEmpty()
                {
                    .workspace!.openDocument(folder)
                }
            }

        case ViewerCommands.OpenPlace:
            if argument.count != 0
            {
                if .isExploring()
                {
                    let explorer = unwrap .explorer
                    let forward  = explorer.treeMode or (explorer.showingPlaces() and .workspace?.folderTreeWindow() == me)
                    if not forward or not (.workspace?.openLinkedExplorerFolder(me, argument) orelse false)
                    {
                        explorer.navigate(argument)
                    }

                    explorer.focusContent()
                }
                else
                {
                    .openExplorer(argument)
                }
            }

        case ViewerCommands.PinFolder:
            var path = argument
            if not path.count
            {
                if not .canPinCurrentFolder()
                {
                    return false
                }

                path = .explorer!.listing.path
            }

            if not .isFolderPinned(path) and not Directory.exists(path)
            {
                return false
            }

            .togglePinnedFolder(path)

        case ViewerCommands.MovePinUp, ViewerCommands.MovePinDown:
            let index = .pinnedFolderIndex(argument)
            if index == Swag.U64.Max or (index == 0 and id == ViewerCommands.MovePinUp)
            {
                return false
            }

            return .movePinnedFolder(argument, id == ViewerCommands.MovePinUp ? index - 1 : index + 1)

        case ViewerCommands.ChooseFolder:
            if .isExploring()
            {
                .explorer!.chooseFolder()
            }
            else
            {
                let chosen = .selectExplorerFolder(Path.directoryName(.currentFile) orelse "")
                if not chosen.isEmpty()
                {
                    discard .endPdfPresentation()
                    .openExplorer(chosen)
                }
            }

        case ViewerCommands.Places:
            discard .endPdfPresentation()
            if .isExploring()
            {
                .explorer!.showPlaces()
            }
            else
            {
                .openExplorer("")
            }

        case ViewerCommands.ReturnToExplorer:
            if not .returnFromLocationViewer()
            {
                discard .endPdfPresentation()
                .closeFile()
            }

        case ViewerCommands.Close:
            discard .endPdfPresentation()
            if .workspace and .workspace.scene()
            {
                .workspace.closeDocument(.workspace.activeDocument())
            }
            else
            {
                .closeFile()
            }

        case ViewerCommands.Dismiss:
            if .informationFloats() and not .infoSheet.isLocallyVisible()
            {
                .workspace!.closeComparisonSheet()
            }
            else if .infoSheet.isLocallyVisible() and .informationFloats()
            {
                .keepInformation(false)
                .closeInformation()
            }
            else if .searchShown and not .isExploring()
            {
                .hideSearch()
            }
            else if .endPdfPresentation()
            {
                return true
            }
            else if .workspace?.scene()?.maximized orelse false
            {
                .workspace!.toggleMaximized()
            }
            else if .fullScreen
            {
                .setFullScreen(false)
            }

        case ViewerCommands.Reload:
            if .isLocationViewer() and .locationView.refresh
            {
                .locationView.refresh()
            }
            else
            {
                .reloadCurrentFile()
            }

        case ViewerCommands.Print:
            .printCurrentView()

        case ViewerCommands.Back where not .isExploring():
            .stepReading(-1)

        case ViewerCommands.Forward where not .isExploring():
            .stepReading(1)

        case ViewerCommands.DocumentBack:
            .stepReading(-1)

        case ViewerCommands.DocumentForward:
            .stepReading(1)

        case ViewerCommands.PreviousFile:
            .navigate(-1)

        case ViewerCommands.NextFile:
            .navigate(1)

        case ViewerCommands.ExploreContents:
            .toggleContents()

        case ViewerCommands.OpenDefault, ViewerCommands.OpenWith,
             ViewerCommands.Locate, ViewerCommands.CopyPath, ViewerCommands.CopyName:
            if let explorer = .explorer where .isExploring() and explorer.hasArchiveEntry(explorer.selected)
            {
                explorer.runArchiveEntryAction(id, explorer.selected)
            }
            else
            {
                .runFileAction(id, .fileActionPath())
            }

        case ViewerCommands.Forget where hasFile:
            .historyWindow().forgetRecent(.currentFile.toString())

        case ViewerCommands.SameKind:
            .setFolderSameKind(not .folderSameKind)

        case ViewerCommands.ClearHistory:
            .historyWindow().confirmClearRecent()

        case ViewerCommands.ViewerRecent:
            .showViewerRecent()

        case ViewerCommands.OpenViewerRecent:
            if not .canOpenViewerRecent(argument)
            {
                return false
            }

            .queueFile(argument, recentViewer: .recentViewerKey())

        case ViewerCommands.ClearViewerRecent:
            .clearViewerRecent()

        case ViewerCommands.KeepViewerRecent:
            if .recentViewerKey().count == 0 or
               .recentViewerPrivate() or
               (argument.count and argument != "true" and argument != "false")
            {
                return false
            }

            let history = .historyWindow()
            let enabled = argument.count ? argument == "true" : not history.keepViewerRecent
            if history.keepViewerRecent == enabled
            {
                return true
            }

            history.keepViewerRecent = enabled
            history.privacy.dirty    = true
            catch history.saveState()
            .refreshViewerRecent()

        case ViewerCommands.Find:
            .showSearch()

        case ViewerCommands.GoToLine:
            if not .canGoToLine()
            {
                return false
            }

            if not argument.count
            {
                .lens.open(":")
            }
            else if let comparison = .lineComparison()
            {
                comparison.goToLine(argument)
            }
            else if .currentView is Viewers.PlainText.Panel as text
            {
                text.sendCommandEvent(id, argument)
            }

        case ViewerCommands.FindNext:
            .findNext()

        case ViewerCommands.HiddenItems:
            .applyHiddenItems(not .showHiddenItems)
            catch .saveState()

        case ViewerCommands.SearchBelow, ViewerCommands.SearchFolder:
            if not .isExploring() or not .explorer!.canSearchBelow()
            {
                return false
            }

            .explorer!.setSearchBelow(id == ViewerCommands.SearchBelow, argument)

        case ViewerCommands.RemoveCriterion:
            return .isExploring() and .explorer!.removeCriterion(argument)

        case ViewerCommands.ShowInItsFolder:
            if not .isExploring()
            {
                return false
            }

            let explorer = unwrap .explorer
            if argument.count
            {
                explorer.showInItsFolder(argument)
            }
            else if explorer.search.active and explorer.selected < explorer.entries.count
            {
                explorer.showInItsFolder(explorer.entries[explorer.selected].path)
            }

        case ViewerCommands.OnlineMovies, ViewerCommands.OnlineMusic:
            .applyOnlineMedia(id == ViewerCommands.OnlineMovies ? not .onlineMovies : .onlineMovies,
                              id == ViewerCommands.OnlineMusic ? not .onlineMusic : .onlineMusic)
            catch .saveState()
            .information.request()
            .refreshInformation()

        case ViewerCommands.FindPrevious:
            .findPrevious()

        case ViewerCommands.SearchResults:
            .toggleSearchResults()

        case ViewerCommands.SearchMatch:
            if .canOpenSearchResults() and not .searchResults.isLocallyVisible()
            {
                .toggleSearchResults()
            }

        case ViewerSearchResults.ContextCommand:
            .searchResults.toggleContext()

        case ViewerCommands.SearchProjection:
            .toggleSearchProjection()

        case ViewerCommands.SearchMode:
            .setSearchOption(id)

        case ViewerCommands.FilterMode:
            .setSearchOption(id)

        case ViewerCommands.MatchCase:
            .setSearchOption(id)

        case ViewerCommands.WholeWord:
            .setSearchOption(id)

        case ViewerCommands.RegularExpression:
            .setSearchOption(id)

        case ViewerCommands.FullScreen:
            if not .endPdfPresentation()
            {
                .setFullScreen(not .fullScreen)
            }

        case ViewerCommands.Outline:
            if not .currentSidePanelButton or .currentSidePanelButton.id != OutlineToggleId
            {
                return false
            }

            .toggleSidePanel()

        case ViewerCommands.SidePanel:
            .toggleSidePanel()

        case ViewerCommands.PlayOnce:
            .setPlayMode(.Once)

        case ViewerCommands.PlayRepeat:
            .setPlayMode(.Repeat)

        case ViewerCommands.PlayFolder:
            .setPlayMode(.Folder)

        case ViewerCommands.PlayShuffle:
            .setPlayMode(.Shuffle)

        default:
            return .runExplorerCommand(id)
        }

        return true
    }

    private mtd toggleSidePanel()
    {
        if not .currentSidePanelButton
        {
            return
        }

        let toggle = .currentSidePanelButton
        toggle.setChecked(not toggle.isChecked)
        toggle.sigCheckedChanged.call(toggle)
    }

    // The tree a command of the folders reaches: the one of this Explorer, or the one beside it.
    private mtd placesTree()->maybe *ExplorerFolderTree
    {
        if .isExploring() and .explorer!.treeMode
        {
            return .explorer!.folderTree
        }

        let explorer = .workspace?.folderTreeWindow()?.explorer
        return explorer and explorer.treeMode ? explorer.folderTree : null
    }

    // Runs one command of the explored folder, and reports whether it was one.
    private mtd runExplorerCommand(id: WndId)->bool
    {
        if not .explorer
        {
            return false
        }

        let explorer = .explorer
        switch id
        {
        case ViewerCommands.Back:
            explorer.goBack()

        case ViewerCommands.Forward:
            explorer.goForward()

        case ViewerCommands.Up:
            explorer.goUp()

        case ViewerCommands.Refresh:
            explorer.forceRefresh()

        case ViewerCommands.FolderTree:
            return .workspace?.toggleFolderTree(me) orelse false

        case ViewerCommands.CollapseAll:
            let tree = .placesTree()
            if not tree
            {
                return false
            }

            tree.collapseAll()

        case ViewerCommands.TreeFiles:
            if not .isExploring() or not .explorer.treeMode
            {
                return false
            }

            let explorer = .explorer
            explorer.setTreeFiles(explorer.treeShowsFiles() ? TreeFilesChoice.Hidden : TreeFilesChoice.Shown)

        case ViewerCommands.TreeMode:
            if not .isExploring()
            {
                return false
            }

            explorer.changeView(func(explorer)
            {
                explorer.setTreeMode(not explorer.treeMode)
                explorer.focusContent()
                catch explorer.window.saveState()
            })

        case ViewerCommands.ClearCaches:
            explorer.clearCaches()

        case ViewerCommands.StopSearch:
            explorer.stopSearch()

        case ViewerCommands.SkippedPlaces:
            explorer.showSkippedPlaces()

        case ViewerCommands.ClearFilter:
            explorer.clearFilters()
            explorer.focusContent()

        case ViewerCommands.EditLocation:
            explorer.address.beginEdit()

        case ViewerCommands.CopyLocation:
            .runFileAction(id, explorer.locationText())

        case ViewerCommands.OpenSystemFolder:
            if not explorer.listing.isArchive
            {
                .runFileAction(id, explorer.listing.path)
            }

        case ViewerCommands.RevealArchive:
            .runFileAction(id, explorer.nativeArchivePath())

        case ViewerCommands.FilterAll, ViewerCommands.FilterVideos,
             ViewerCommands.FilterImages, ViewerCommands.FilterAudio,
             ViewerCommands.FilterDocuments, ViewerCommands.FilterSubtitles,
             ViewerCommands.FilterArchives, ViewerCommands.FilterFolders:
            for command, index in ViewerCommands.KindFilters where id == command
            {
                explorer.setKindFilter(ExplorerKindFilterValues[index])
                return true
            }

        case ViewerCommands.SortAscending, ViewerCommands.SortDescending:
            explorer.sortBy(explorer.sortColumn, id == ViewerCommands.SortDescending)

        case ViewerCommands.ChooseMusic:
            explorer.chooseMusic()

        case ViewerCommands.OpenChosen:
            explorer.openSelection()

        case ViewerCommands.TestArchive:
            explorer.startArchiveVerification()

        case ViewerCommands.CancelArchiveTest:
            explorer.verification.task.cancel()

        case ViewerCommands.ExtractAll:
            explorer.chooseExtraction(all: true)

        case ViewerCommands.ExtractChosen:
            explorer.chooseExtraction(all: false)

        case ViewerCommands.ThumbnailCaptions:
            explorer.setTileCaption(not explorer.showTileCaption)

        case ViewerCommands.ColumnsFit:
            explorer.fitColumns()

        case ViewerCommands.ColumnsReset:
            explorer.resetColumns()

        case ViewerCommands.AlbumPlay:
            explorer.playAlbum(false)

        case ViewerCommands.AlbumShuffle:
            explorer.playAlbum(true)

        case ViewerCommands.SortName, ViewerCommands.SortType, ViewerCommands.SortSize,
             ViewerCommands.SortModified, ViewerCommands.SortPacked,
             ViewerCommands.SortMethod, ViewerCommands.SortPermissions:
            let column = sortColumnOf(id)
            if explorer.listing.isArchive or not archiveColumnOnly(column)
            {
                explorer.sortBy(column, explorer.descending)
            }

        default:
            for command, index in ViewerCommands.Columns where id == command
            {
                let column = ExplorerColumnValues[index + 1]
                explorer.showColumn(column, not explorer.columns.has(column))
                return true
            }

            for command, index in ViewerCommands.Modes where id == command
            {
                explorer.changeView(func|index|(explorer)
                {
                    explorer.setMode(ExplorerModeValues[index])
                    if not explorer.privateView
                    {
                        catch explorer.window.saveState()
                    }
                })

                return true
            }

            for command, index in ViewerCommands.Boards where id == command
            {
                explorer.changeView(func|index|(explorer)
                {
                    explorer.forceBoard(index != 0, index ? ExplorerBoardValues[index - 1] : .Grid)
                })
                return true
            }

            for command, index in ViewerCommands.Artwork where id == command
            {
                explorer.setArtworkSource(ExplorerArtworkSourceValues[index])
                return true
            }

            return false
        }

        return true
    }

    mtd informationOpen()->bool => .infoSheet.isLocallyVisible() or
                                   (.workspace?.comparisonSheet?.panel.isLocallyVisible() orelse false)

    // Reports whether information covers the document, so that Escape puts it away. Docked, it is a
    // pane beside the work, and stays until its own key closes it.
    mtd informationFloats()->bool
    {
        if .sharedInformation()
        {
            return .workspace!.inspectorLane() == 0
        }

        if .infoSheet.isLocallyVisible() and not .infoSheet.docked
        {
            return true
        }

        return .workspace and
               .workspace.comparisonLane() == 0 and
               (.workspace.comparisonSheet?.panel.isLocallyVisible() orelse false)
    }

    // Shows the sheet of readings about the open file or the explored folder, or hides it.
    mtd toggleInformation()
    {
        if .workspace and .workspace.wantsComparisonSheet()
        {
            .workspace.toggleComparisonSheet()
            return
        }

        if .currentFile.isEmpty() and not .isExploring()
        {
            .closeInformation()
            return
        }

        if .infoSheet.isLocallyVisible()
        {
            .keepInformation(false)
            .closeInformation()
            return
        }

        .keepInformation(true)
        .openInformation()
    }

    // Remembers whether the reader wants the information beside whatever the window shows.
    mtd keepInformation(kept: bool)
    {
        .historyWindow().informationKept = kept
    }

    // Puts the information the reader left open beside the document that takes the window. It never
    // comes back over a document: without the room to dock, it waits for its key.
    mtd restoreInformation()
    {
        if .thumbnailMode or
           not .historyWindow().informationKept or
           not .isWorkspaceActive() or
           .infoSheet.isLocallyVisible() or
           not .docksInformation() or
           .currentFile.isEmpty() and
           not .isExploring() or
           (.workspace?.focusOnGrid orelse false) or
           (.workspace?.wantsComparisonSheet() orelse false)
        {
            return
        }

        .openInformation()
    }

    // Opens the sheet of readings on what the window shows.
    mtd openInformation()
    {
        if .shortSearch() and not .docksInformation()
        {
            .hideSearch()
        }

        .placeInformation()
        .refreshInformation()
        .infoSheet.open()
        .sheetToggled(true)
    }

    // Closes the sheet of readings, and gives its room back to the document.
    mtd closeInformation()
    {
        .rememberInformationWidth()
        .infoSheet.close()
        .sheetToggled(false)
    }

    // Refreshes the sheet and its caption action while leaving the document in place.
    mtd sheetToggled(open: bool)
    {
        // The lane takes one panel: the information closes the one of the viewer.
        let side = .currentSidePanelButton
        if open and .infoSheet.docked and not .sharedInformation() and side and side.id != OutlineToggleId and side.isChecked
        {
            side.setChecked(false)
            side.sigCheckedChanged.call(side)
        }

        .placeInformation()
        .refreshExplorerCaption()
        if open
        {
            .information.request()
        }
        else
        {
            .information.stop()
        }

        .layoutFloatingParts()
        if .workspace and .isWorkspaceActive() and (.sharesTools() or .workspace.inspector.isLocallyVisible())
        {
            .workspace.layoutScene()
        }
    }

    // Describes what the window shows in the information sheet: the open file, or the item chosen
    // in the explored folder.
    mtd refreshInformation()
    {
        if .information.refreshing
        {
            return
        }

        if .isExploring() or (.currentFile.isEmpty() and .explorerActive and .explorer)
        {
            .information.selectExplorer(unwrap .explorer)
            .information.describe(.infoSheet, includeAction: true)
        }
        else if not .currentFile.isEmpty()
        {
            if .explorer and (.explorer.describesFile(.currentFile) or .isArchivePreview())
            {
                .information.selectExplorer(.explorer)
            }
            else
            {
                .information.selectFile()
            }

            .information.describe(.infoSheet)
        }
        else
        {
            .infoSheet.close()
        }
    }

    // Applies one choice of the search options and runs the search again under it.
    mtd setSearchOption(id: WndId)
    {
        switch id
        {
        case ViewerCommands.SearchMode:
            if not .searchFilterMode
            {
                return
            }

            .searchFilterMode = false

        case ViewerCommands.FilterMode:
            if .searchFilterMode
            {
                return
            }

            .searchFilterMode = true

        case ViewerCommands.MatchCase:
            .searchMatchCaseOption = not .searchMatchCaseOption

        case ViewerCommands.WholeWord:
            .searchWholeWordOption = not .searchWholeWordOption

        case ViewerCommands.RegularExpression:
            .searchRegexOption = not .searchRegexOption

        default:
            return
        }

        // A query that was literal may be incomplete regexp syntax, and vice versa. Re-run the
        // field validator before deciding whether there is work to schedule.
        discard .searchBox.revalidate()
        .refreshSearchPresentation()
        .restartSearch(keepPosition: .hasScrolledSource())
        catch .saveState()
    }
}

// Returns the column of the explored listing a sort command orders by.
func sortColumnOf(id: WndId)->u32
{
    switch id
    {
    case ViewerCommands.SortType:        return 1
    case ViewerCommands.SortSize:        return 2
    case ViewerCommands.SortModified:    return 3
    case ViewerCommands.SortPacked:      return cast(u32, ExplorerColumn.Packed)
    case ViewerCommands.SortMethod:      return cast(u32, ExplorerColumn.Method)
    case ViewerCommands.SortPermissions: return cast(u32, ExplorerColumn.Permissions)
    default: return 0
    }
}

// Returns the command name of ordering the explored listing by `column`.
func sortCommandName(column: u32)->string
{
    let texts = appStrings()
    switch column
    {
    case 1:  return texts.cmd_SortType
    case 2:  return texts.cmd_SortSize
    case 3:  return texts.cmd_SortModified
    case 5, 6, 7, 8, 9, 10: return explorerColumnTitle(ExplorerColumnValues[column])
    case 11: return texts.cmd_SortPacked
    case 12: return texts.cmd_SortMethod
    case 13: return texts.cmd_SortPermissions
    default: return texts.cmd_SortName
    }
}

struct PathOptions { path: String }
struct ExplorerColumnPlace { column: ExplorerColumn, position: u32 }

struct PlaceSectionOptions
{
    #[CommandLine.ArgParams(help: "Section of places to fold or unfold.")]
    section: ViewerHomePlaceGroup
}

struct PinPlaceOptions
{
    #[CommandLine.ArgParams(help: "Pinned folder to move.")]
    path: String

    #[CommandLine.ArgParams(help: "New place in the list, from 1.")]
    position: u64
}

private struct QueryOptions
{
    #[CommandLine.ArgParams(help: "Names and facts to look for. Without it, the current query is kept.")]
    query: String
}

private struct CriterionOptions
{
    #[CommandLine.ArgParams(help: "Criterion to remove, as the query writes it, such as ext:md. Without it, the last one is removed.")]
    criterion: String
}

struct LinkOptions
{
    #[CommandLine.ArgParams(help: "Web address to open in the browser.")]
    url: String

    #[CommandLine.ArgParams(help: "File to open in this window.")]
    path: String

    #[CommandLine.ArgParams(help: "Heading to show in that file.")]
    section: String
}

private struct RecentRetentionOptions { enabled: bool }

private struct ViewerOptions
{
    #[CommandLine.ArgParams(help: "Key of a viewer that can show the current file.")]
    viewer: String
}

private struct OffsetOptions
{
    #[CommandLine.ArgParams(help: "Position of the first byte, from 0.")]
    offset: u64

    #[CommandLine.ArgParams(help: "Number of bytes to highlight.")]
    length: u64
}

struct TabOptions
{
    #[CommandLine.ArgParams(help: "Number of the tab, from 1.")]
    tab: u64
}

struct SearchMatchOptions
{
    #[CommandLine.ArgParams(help: "Number of the match in the search results, from 1.")]
    match: u64
}

private struct SearchContextOptions
{
    #[CommandLine.ArgParams(help: "Characters to show on each side of a match: 12, 24 or 48.")]
    radius: u64
}

impl ViewerWindow
{
    mtd runWindowCommand(id: WndId, arguments: [..] const string)->bool
    {
        if let entry = .index.locationCommand(id)
        {
            return .runLocationCommand(entry, id == entry.chooseCommand, arguments)
        }

        if not arguments.count
        {
            return .runCommand(id)
        }

        if arguments.count == 1 and not Commands.isNamed(.sendComputeCommandStateEvent(id).argumentType, arguments[0])
        {
            return .runCommand(id, arguments[0])
        }

        if isArchiveEntryAction(id) and
           Commands.isNamed(#typeof(ArchiveEntryOptions), arguments[0])
        {
            var options: ArchiveEntryOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            if .isExploring()
            {
                .explorer!.runArchiveEntryAction(id, ref options)
            }

            return true
        }

        if id == ViewerCommands.OpenPlace or
           id == ViewerCommands.PinFolder or
           id == ViewerCommands.MovePinUp or
           id == ViewerCommands.MovePinDown or
           id == ViewerCommands.ShowInItsFolder
        {
            var options: PathOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            if id != ViewerCommands.OpenPlace and options.path.isEmpty()
            {
                return true
            }

            return .runCommand(id, options.path)
        }

        if isPathMenuAction(id)
        {
            var options: PathOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            .runFileAction(id, options.path)
            return true
        }

        switch id
        {
        case ViewerCommands.ToggleSection:
            var options: PlaceSectionOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            .togglePlaceSection(options.section)

        case ViewerCommands.MovePinTo:
            var options: PinPlaceOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            if options.position
            {
                discard .movePinnedFolder(options.path, options.position - 1)
            }

        case ViewerCommands.OpenLink:
            var options: LinkOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            if Env.isWebUrl(options.url)
            {
                discard Env.openUrl(options.url)
            }
            else if File.exists(options.path)
            {
                .followDocumentLink(options.path, options.section)
            }

        case ViewerCommands.SearchBelow:
            var options: QueryOptions
            discard catch Commands.parse(ref options, arguments) { return false }
            return .runCommand(id, options.query)

        case ViewerCommands.RemoveCriterion:
            var options: CriterionOptions
            discard catch Commands.parse(ref options, arguments) { return false }
            return .runCommand(id, options.criterion)

        case ViewerCommands.OpenViewerRecent:
            var options: PathOptions
            discard catch Commands.parse(ref options, arguments) { return false }
            return not options.path.isEmpty() and .runCommand(id, options.path)

        case ViewerCommands.Open, ViewerCommands.OpenSibling, ViewerCommands.Explore:
            var options: PathOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            if not options.path.isEmpty()
            {
                discard .runCommand(id, options.path)
            }

        case ViewerCommands.KeepViewerRecent:
            var options: RecentRetentionOptions
            let parsed = catch Commands.parse(ref options, arguments) { return false }
            return parsed.isSet(ref options.enabled) and .runCommand(id, options.enabled ? "true" : "false")

        case ViewerCommands.ChooseViewer:
            var options: ViewerOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            if not options.viewer.isEmpty()
            {
                discard .runCommand(id, options.viewer)
            }

        case ViewerCommands.GoToLine:
            let position = Viewer.positionArgument(arguments)
            if not position.isEmpty()
            {
                discard .runCommand(id, position)
            }

        case ViewerCommands.RevealOffset:
            var options: OffsetOptions
            let result = catch Commands.parse(ref options, arguments) { return true }
            if result.isSet(ref options.offset) and .acceptsViewCommands()
            {
                .revealLensOffset(options.offset, options.length)
            }

        case ViewerCommands.SearchMatch:
            var options: SearchMatchOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            if options.match and .canOpenSearchResults()
            {
                .searchResults.revealMatch(options.match - 1)
            }

        case OutlineHeadingCommand:
            .activeDocumentOutline()?.goToHeading(arguments)

        case ViewerSearchResults.ContextCommand:
            var options: SearchContextOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            .searchResults.setContextRadius(options.radius)

        case PaneCommands.SetKind:
            var options: PaneKindOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            return .workspace?.setPaneForm(me, options.kind) orelse false

        case PaneCommands.Add:
            var options: PaneAddOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            return .workspace?.addPane(options.side, options.kind) orelse false

        case PaneCommands.Follow:
            var options: PaneFollowOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            return .workspace?.followPane(me, options.source) orelse false

        case PaneCommands.Open:
            var options: PaneOpenOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            return .workspace?.openPane(options.path, options.placement, options.source) orelse false

        case TabCommands.Select, TabCommands.Close, TabCommands.CloseOthers:
            var options: TabOptions
            discard catch Commands.parse(ref options, arguments) { return true }
            let workspace = .workspace
            if workspace and options.tab and options.tab <= workspace.scenes.count
            {
                let index = options.tab - 1
                switch id
                {
                case TabCommands.Select:      workspace.selectScene(index)
                case TabCommands.Close:       workspace.closeScene(index)
                case TabCommands.CloseOthers: workspace.closeTabs(keep: index)
                }
            }

        default:
            return false
        }

        return true
    }
}
