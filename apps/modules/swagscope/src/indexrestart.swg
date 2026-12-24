#global internal

using Core, Gui

const IndexRestartCommand          = "scope.files.restartAsAdministrator"
const IndexRestartArgument         = "--resume-ntfs="
private const IndexRestartMaxBytes = 16 * 1024 * 1024_u64

struct IndexRestart
{
    child:     maybe [*] const void
    ready:     maybe [*] const void
    timer:     maybe *Timer
    deadline:  u64
    snapshot:  String
    launching: bool
    handedOff: bool
    toast:     maybe *Toast
}

struct IndexRestartSession
{
    active:     bool
    bounds:     Math.Rectangle
    maximized:  bool
    fullScreen: bool
    query:      String
    caretFirst: u64
    caretLast:  u64
    selection:  String
    command:    String
    page:       u64
    volume:     String
    scenes:     Array!{SavedScene}
    tab:        u64
}

func indexRestartArgument(arguments: [..] const string)->string
{
    for argument in arguments where Utf8.startsWith(argument, IndexRestartArgument)
    {
        return argument[IndexRestartArgument.count to]
    }

    return ""
}

func indexRestartPath(id: string)->String
{
    return Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "restart", Format.toString("%.tagbin", id))
}

private func indexRestartSchema()->Guid128
{
    var id: Guid128
    discard Guid128.tryParse("a85fc199-c056-45d7-bab8-2e180fe76451", ref id)
    return id
}

impl IndexRestartSession
{
    func load(path: string)->IndexRestartSession fail
    {
        let bytes    = try File.readAllBytes(path, IndexRestartMaxBytes)
        let document = try Serialization.TagBin.decode(bytes.toSlice())
        if try document.getTypeId() != indexRestartSchema() or try document.getSchemaVersion() != 1
        {
            fail Errors.InvalidFormatError{"invalid restart session format"}
        }

        var fields = try document.field(0)
        if fields.id != 1 or document.count() != 1
        {
            fail Errors.InvalidFormatError{"missing restart session"}
        }

        var state:      IndexRestartSession
        var serializer: Serialization.Serializer
        try serializer.startNamed(ref fields.value, false)
        try state.serialize(ref serializer)
        try serializer.serialize("Scope.Scenes", ref state.scenes)
        try serializer.serialize("Scope.ActiveScene", ref state.tab)
        try serializer.end()
        if state.bounds.isEmpty()
        {
            fail Errors.InvalidFormatError{"restart session has no window bounds"}
        }

        state.active = true
        return state
    }

    mtd save(workspace: *ViewerWorkspace, path: string) fail
    {
        var fields:     Serialization.Value
        var serializer: Serialization.Serializer
        try serializer.startNamed(ref fields, true)
        try .serialize(ref serializer)
        workspace.serializeScenes(ref serializer, handoff: true)
        try serializer.end()

        var document = try Serialization.Value.record(indexRestartSchema(), 1)
        try document.addField(1, fields)
        let bytes = try Serialization.TagBin.encode(ref document)
        if bytes.count > IndexRestartMaxBytes
        {
            fail Errors.InvalidFormatError{"restart session is too large"}
        }

        try Directory.create(unwrap Path.directoryName(path), recurse: true)
        defer #fail discard catch File.delete(path)
        let written = try File.writeAllBytes(path, bytes.toSlice())
        if written != bytes.count
        {
            fail Swag.SystemError{"could not save the restart session"}
        }
    }

    private mtd serialize(serializer: *Serialization.Serializer) fail
    {
        try serializer.serialize("bounds", ref .bounds)
        try serializer.serialize("maximized", ref .maximized)
        try serializer.serialize("fullScreen", ref .fullScreen)
        try serializer.serialize("query", ref .query)
        try serializer.serialize("caretFirst", ref .caretFirst)
        try serializer.serialize("caretLast", ref .caretLast)
        try serializer.serialize("selection", ref .selection)
        try serializer.serialize("command", ref .command)
        try serializer.serialize("page", ref .page)
        try serializer.serialize("volume", ref .volume)
    }
}

impl ViewerWorkspace
{
    mtd canRestartForNtfs()->bool
    {
        return not .automation and
               not .indexRestart.launching and
               not .indexRestart.timer and
               canLaunchIndexRestart()
    }

    mtd captureIndexRestart(document: *ViewerWindow)->IndexRestartSession
        where ends document.privacy
    {
        let surface    = unwrap .surface
        let fullScreen = .primary.fullScreen
        let maximized  = fullScreen ? .primary.fullScreenWasMaximized : surface.isMaximized
        let bounds     = fullScreen ? .primary.fullScreenRestorePosition :
                         maximized ? surface.restoredPosition : surface.position
        var state = IndexRestartSession{bounds: bounds, maximized: maximized, fullScreen: fullScreen,
                                        volume: deniedFileIndexVolume()}
        let query = document.lens.query()
        let input = Lens.splitPrefix(query)
        if document.lens.isOpen() and input.prefix == .File
        {
            let search    = FileSearchQuery.create(input.rest)
            var remembers = true
            for folder in search.folders() where not document.privacy.mayRemember(folder.toString())
            {
                remembers = false
                break
            }

            if remembers
            {
                state.query = query
                let caret = document.lens.querySelection()
                state.caretFirst = caret.first
                state.caretLast  = caret.last
                state.page       = document.fileLensSearch.pageOffset
                if let entry = document.lens.chosenEntry() where entry.pathDetail and entry.arguments.count
                {
                    let token = entry.arguments[0].toString()
                    if Utf8.startsWith(token, "path: ") and document.privacy.mayRemember(token[6 to])
                    {
                        state.command   = entry.commandId() orelse ""
                        state.selection = token
                    }
                }
            }
        }

        return state
    }

    mtd restoreIndexRestart()
    {
        let state = ref .indexRestartSession
        .restored    = #move state.scenes
        .restoredTab = state.tab
        .scanSavedScenes()
        if .restoreScan.started
        {
            .finishSceneRestore()
        }
        else
        {
            .restoreScenes()
        }

        if state.fullScreen
        {
            .primary.setFullScreen(true)
            .primary.fullScreenWasMaximized = state.maximized
        }
        else if state.maximized
        {
            .surface?.showMaximized(state.bounds)
        }

        if not state.query.isEmpty()
        {
            let document = .activeDocument()
            let search   = ref document.fileLensSearch
            search.restoreQuery    = Lens.splitPrefix(state.query).rest
            search.restorePage     = state.page
            search.restoreCommand  = #move state.command
            search.restoreArgument = #move state.selection
            document.lens.open(state.query)
            document.lens.setQuerySelection(state.caretFirst, state.caretLast)
        }

        state.active = false
    }

    mtd pollIndexRestart()
    {
        let status = .indexRestart.poll()
        if status == .Waiting
        {
            return
        }

        .stopTimer(ref .indexRestart.timer)
        .indexRestart.clear()
        if status == .Ready
        {
            .indexRestart.handedOff = true
            .app().postQuitEvent()
            return
        }

        .activeDocument().showIndexRestartFailure("")
    }
}

enum IndexRestartStatus
{
    Waiting
    Ready
    Failed
}

impl ViewerWindow
{
    mtd registerIndexRestartCommand(catalog: *Commands.Catalog) fail
        where ends catalog
    {
        if not .workspace
        {
            return
        }

        let workspace: *ViewerWorkspace = .workspace
        let strings = appStrings()
        let command = Commands.Binding{spec: {name: IndexRestartCommand, title: strings.lens_RestartForIndex,
                                              description: strings.help_RestartForIndex},
                                       disabled: not workspace.canRestartForNtfs(),
                                       invoke: func|workspace|(_, arguments, _) fail
                                       {
                                           if arguments.count
                                           {
                                               fail Errors.BadParameterError{"restarting as administrator takes no arguments"}
                                           }

                                           let document = workspace.activeDocument()
                                           try workspace.startIndexRestart(document)
                                       }}
        try catalog.join("scope.files", "File Index", [command])
    }

    mtd showIndexRestartFailure(detail: string)
        where ends any ViewerWorkspace.children
    {
        let workspace = unwrap .workspace
        if not workspace.indexRestart.toast
        {
            workspace.indexRestart.toast = Toast.create(workspace)
        }

        workspace.indexRestart.toast.show(appStrings().ui_IndexRestartFailed, detail, .Failure)
    }
}
