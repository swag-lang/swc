using Core, Core.Errors, Gui, Pixel, Video

private const EmptyInput = #raw """{"type":"object","additionalProperties":false}"""

private struct FileRequest
{
    path: String
}

private struct WindowRect
{
    x, y:   s32
    width:  s32
    height: s32
}

private struct OpenRequest
{
    paths:    Array!{String}
    layout:   String
    rect:     WindowRect
    activate: bool = true
}

private struct OpenResult
{
    paths: Array!{String}
    rect:  WindowRect
}

private struct FileInspection
{
    path:            String
    size:            u64
    directory:       bool
    viewers:         Array!{String}
    width:           s32
    height:          s32
    durationSeconds: f64
}

private struct ModelState
{
    path:              String
    status:            String
    commandTarget:     String
    cameraRevision:    u64
    displayedRevision: u64
    displayedRequest:  u64
    position:          Math.Vector3
    target:            Math.Vector3
    yawDegrees:        f32
    pitchDegrees:      f32
    verticalFov:       f32
    distance:          f32
    sceneRadius:       f32
    frame:             u64
    renderPending:     bool
    animationPlaying:  bool
    rect:              WindowRect
}

private var g_McpWorkspace: maybe *ViewerWorkspace

func runScopeMcp() fail
{
    let tools: [5] Mcp.Tool = [
        {"inspect_file",  "Report local file size, eligible Scope viewers, and available image or video metadata.",                      #raw """
        {"type":"object","properties":{"path":{"type":"string"}},"required":["path"],"additionalProperties":false}
        """,                                                                                                                                                                                                                                                                                                                                                                                                                     ref inspectMcpFile},
        {"open_files",    "Open local files or folders in a Scope window. Use list_commands to discover actions for the active viewer.", #raw """
        {"type":"object","properties":{"paths":{"type":"array","items":{"type":"string"},"minItems":1,"maxItems":16},"layout":{"enum":["auto","side_by_side","grid"]},"rect":{"type":"object","properties":{"x":{"type":"integer"},"y":{"type":"integer"},"width":{"type":"integer","minimum":1,"maximum":65535},"height":{"type":"integer","minimum":1,"maximum":65535}},"required":["width","height"],"additionalProperties":false},"activate":{"type":"boolean","default":true}},"required":["paths"],"additionalProperties":false}
        """, ref openMcpFiles},
        {"get_camera",    "Report the active 3D model's load state, camera pose and last displayed frame.",                              EmptyInput,                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    ref getMcpCamera},
        {"list_commands", "Discover Swag Scope commands and their targets, with help and arguments.",                                    Lens.ListCommandSchema,                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        ref listScopeCommands},
        {"run_command",   "Run a named command in Swag Scope, optionally on an explicit target.",                                        Lens.RunCommandSchema,                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         ref runScopeCommand}]
    try Mcp.serve("swagscope", tools, ref pumpScope)
}

private func pumpScope()->bool
{
    if g_McpWorkspace and g_App.runHostedFrame()
    {
        return true
    }

    g_McpWorkspace = null
    return false
}

private func scopeMcpLens()->*Lens.View fail
{
    if let workspace = g_McpWorkspace
    {
        return workspace.activeDocument().lens
    }

    var index     = createViewerPluginRegistry()
    let workspace = try createScopeWorkspace(#move index, {}, automation: true)
    g_McpWorkspace = workspace
    workspace.surface!.show()
    g_App.beginHostedRun()
    if not pumpScope()
    {
        fail SystemError{"The Swag Scope window closed"}
    }

    return workspace.activeDocument().lens
}

private func listScopeCommands(args: string)->String fail
{
    let lens    = try scopeMcpLens()
    let catalog = try scopeCommandCatalog()
    return try lens.listMcpCommands(args, modules: ref catalog)
}

private func runScopeCommand(args: string)->String fail
{
    let lens    = try scopeMcpLens()
    let catalog = try scopeCommandCatalog()
    return try lens.runMcpCommand(args, modules: ref catalog)
}

private func scopeCommandCatalog()->Commands.Catalog fail
{
    var catalog: #returntype
    if let workspace = g_McpWorkspace
    {
        for scene in workspace.scenes where scene
        {
            for ref view in scene.views
            {
                if let document = view.document
                {
                    try registerDocumentCommands(ref catalog, document)
                }
            }
        }
    }

    return catalog
}

private func registerDocumentCommands(catalog: *Commands.Catalog, document: *ViewerWindow) fail
{
    if document.pendingFile.isEmpty() and document.activeChoiceIndex < document.instances.count
    {
        let session = ref document.instances[document.activeChoiceIndex]
        if let source = session.commandSource where session.view and session.view == document.currentView
        {
            try source(catalog, document.currentFile)
        }
    }
}

private func inspectMcpFile(arguments: string)->String fail
{
    let input = try Mcp.decode!{FileRequest}(arguments)
    defer Memory.delete(input)
    if input.path.isEmpty() or not Path.isValidPathName(input.path)
    {
        fail BadParameterError{"Inspection needs a local file or folder path"}
    }

    let path   = try Path.absolute(input.path)
    let info   = try File.info(path)
    var result = FileInspection{path: path, size: info.size, directory: info.isDirectory()}
    if not result.directory
    {
        let index = createViewerPluginRegistry()
        for choice in index.choices(path)
        {
            result.viewers.add(choice.key)
        }

        if not result.viewers.isEmpty()
        {
            switch result.viewers[0].toString()
            {
            case "image":
                catch
                {
                    let reader = try ImageReader.map(path)
                    if not reader.info.frames.isEmpty()
                    {
                        let frame = ref reader.info.frames[reader.info.representativeIndex]
                        result.width  = reader.info.canvasWidth ? reader.info.canvasWidth : frame.width
                        result.height = reader.info.canvasHeight ? reader.info.canvasHeight : frame.height
                    }
                }

            case "video":
                catch
                {
                    let reader = try Video.Reader.open(path, pictureOnly: true)
                    result.width  = reader.displayWidth()
                    result.height = reader.displayHeight()
                    result.durationSeconds = reader.durationInSeconds()
                }
            }
        }
    }

    return try Mcp.encode(result)
}

private func openMcpFiles(arguments: string)->String fail
{
    let input = try Mcp.decode!{OpenRequest}(arguments)
    defer Memory.delete(input)
    if input.paths.isEmpty() or input.paths.count > ViewerWorkspace.MaxViews
    {
        fail BadParameterError{"Open accepts 1 to 16 local file or folder paths"}
    }

    for ref path in input.paths
    {
        if path.isEmpty() or not Path.isValidPathName(path.toString())
        {
            fail BadParameterError{"Open needs a valid path for each file or folder"}
        }

        let absolute = try Path.absolute(path.toString())
        discard try File.info(absolute)
        deref path = #move absolute
    }

    let count = input.paths.count
    var layout: SceneLayout
    switch input.layout.toString()
    {
    case "", "auto":     layout = count == 2 ? .SideBySide : .Auto
    case "side_by_side": layout = .SideBySide
    case "grid":         layout = sceneGrid(count)
    default:             fail BadParameterError{"Layout accepts auto, side_by_side, or grid"}
    }

    if layout == .SideBySide and count > 3
    {
        fail BadParameterError{"Side-by-side layout accepts up to three paths"}
    }

    let rect = input.rect
    var bounds: Math.Rectangle
    if rect.x or rect.y or rect.width or rect.height
    {
        if rect.width < 1 or rect.height < 1 or rect.width > 65535 or rect.height > 65535
        {
            fail BadParameterError{"Window dimensions accept 1 to 65535 physical pixels"}
        }

        bounds = {rect.x, rect.y, rect.width, rect.height}
    }

    if let workspace = g_McpWorkspace
    {
        if workspace.scenes.count >= ViewerWorkspace.MaxScenes
        {
            fail SystemError{"Swag Scope has reached its open scene limit"}
        }

        workspace.openScene(input.paths.toSlice(), layout, remember: false)
        if not bounds.isEmpty()
        {
            workspace.surface!.showNormalAt(bounds)
        }

        if input.activate
        {
            workspace.surface!.bringToFront()
        }
    }
    else
    {
        var index     = createViewerPluginRegistry()
        let workspace = try createScopeWorkspace(#move index, bounds, automation: true, activate: input.activate)
        g_McpWorkspace          = workspace
        workspace.startupFiles  = input.paths
        workspace.startupLayout = layout
        workspace.surface!.show()
        g_App.beginHostedRun()
        discard pumpScope()
    }

    let surface = g_App.mainSurface
    if not surface
    {
        fail SystemError{"The Swag Scope window closed"}
    }

    let result = OpenResult{paths: input.paths, rect: screenRect(surface.position)}
    return try Mcp.encode(result)
}

private func screenRect(bounds: Math.Rectangle)->WindowRect
    =>
{cast(s32, bounds.x), cast(s32, bounds.y), cast(s32, bounds.width), cast(s32, bounds.height)}

private func cameraState(model: *Viewers.Model.ModelView)->ModelState
{
    let camera = ref model.camera
    return {
        path: g_McpWorkspace!.activeDocument().currentFile,
        status: "ready",
        commandTarget: model.commandTarget,
        cameraRevision: model.cameraRevision,
        displayedRevision: model.displayedCamera,
        displayedRequest: model.displayedFrame,
        position: camera.position(),
        target: camera.target,
        yawDegrees: camera.yaw.toDegrees(),
        pitchDegrees: camera.pitch.toDegrees(),
        verticalFov: camera.verticalFov.toDegrees(),
        distance: camera.distance,
        sceneRadius: camera.sceneRadius,
        frame: model.paintedFrames,
        renderPending: model.cameraRevision != model.displayedCamera,
        animationPlaying: model.isAnimationPlaying(),
        rect: screenRect(g_App.mainSurface!.position)}
}

private func getMcpCamera(_: string)->String fail
{
    if let workspace = g_McpWorkspace
    {
        let document = workspace.activeDocument()
        var state    = ModelState{path: document.currentFile, status: "no_model", rect: screenRect(workspace.surface!.position)}
        if not document.pendingFile.isEmpty()
        {
            state.path   = document.pendingFile
            state.status = "loading"
        }
        else if document.currentView is Viewers.Model.ModelView as model
        {
            if model.paintedFrames
            {
                return try Mcp.encode(cameraState(model))
            }

            state.status = "loading"
        }

        return try Mcp.encode(state)
    }

    return try Mcp.encode(ModelState{status: "no_window"})
}
