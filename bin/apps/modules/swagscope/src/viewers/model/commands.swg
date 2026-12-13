#global internal
#global namespace Viewers.Model

using Core, Gui

struct ModelCommands {}

impl ModelCommands
{
    const Options     = "scope.model.options"
    const Reset       = "scope.model.resetOptions"
    const Recenter    = "scope.model.resetCamera"
    const Navigation  = "scope.model.cameraMode"
    const CursorOrbit = "scope.model.cursorOrbit"
    const Look        = "scope.model.firstPerson"
    const Grid        = "scope.model.grid"

    const CameraModes = [CursorOrbit, Look]
    const Switches: [?] ViewSwitch = [.EnvironmentBackground, .FrameRate, .Grid, .Bounds, .Normals,
                                     .Wireframe, .Mode, .Log, .DebugDisplay]

    func switchFor(id: WndId)->maybe *const ViewSwitch
    {
        for ref option in Switches where switchWording(deref option).bindId == id
        {
            return option
        }

        return null
    }
}

impl IActionUI for ModelCommands
{
    mtd impl accept(cxt: ActionContext)->bool
    {
        switch cxt.id
        {
        case .Options, .Reset, .Recenter, .Navigation, .CursorOrbit, .Look: return true
        default: return ModelCommands.switchFor(cxt.id) != null
        }
    }

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let view = assume cast(*ModelView, unwrap cxt.wnd)
        let strings = texts()
        var glyph: ThemeIcons
        if let found = ModelCommands.switchFor(cxt.id)
        {
            let option = deref found
            let wording = switchWording(option)
            let disabled = option == .Grid and not view.canShowGrid()
            evt.name = wording.label
            evt.longName = view.settings.isOn(option) and not disabled ? wording.hide : wording.show
            evt.toolTip = evt.longName
            evt.checked = view.settings.isOn(option) and not disabled
            evt.disabled = disabled
            evt.updatedFields |= .LongName | .Checked | .Disabled
            if disabled
            {
                evt.reason = view.renderMode() == .Raster ? strings.ui_EnableDebugForGrid : strings.ui_RasterOnly
                evt.toolTip = evt.reason
                evt.updatedFields |= .Reason
            }

            glyph = wording.icon
        }
        else
        {
            switch cxt.id
            {
            case .Options:
                evt.name = appStrings().cmd_Options
                glyph = .Settings

            case .Reset:
                evt.name = strings.cmd_ResetModelOptions
                glyph = .Undo

            case .Recenter:
                evt.name = strings.cmd_ResetCamera
                glyph = .FitView

            case .Navigation:
                evt.name = strings.cmd_MouseNavigation
                evt.toolTip = Format.toString(strings.ui_MouseNavigationHint, cameraModeLabel(view.cameraMode))
                glyph = .Eye

            case .CursorOrbit, .Look:
                let mode: CameraMode = cxt.id == ModelCommands.CursorOrbit ? .Orbit : .Fly
                evt.name = cameraModeLabel(mode)
                evt.checked = view.cameraMode == mode
                evt.renderingHint = .ExclusiveGroup
                evt.updatedFields |= .Checked | .RenderingHint
                glyph = .Eye
            }

            if evt.toolTip.isEmpty()
            {
                evt.toolTip = evt.name
            }
        }

        evt.icon = view.theme().icon(glyph, themeRowIconSize(view.themeMetrics()))
        evt.updatedFields |= .Name | .Icon | .ToolTip
        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let view = assume cast(*ModelView, unwrap cxt.wnd)
        if let found = ModelCommands.switchFor(cxt.id)
        {
            let option = deref found
            if option != .Grid or view.canShowGrid()
            {
                view.setSwitch(option, not view.settings.isOn(option))
            }

            return true
        }

        switch cxt.id
        {
        case .Options:     view.showOptions()
        case .Reset:       view.resetOptions()
        case .Recenter:    view.resetCamera()
        case .Navigation:  view.showMouseNavigation()
        case .CursorOrbit: view.setCameraMode(.Orbit)
        case .Look:        view.setCameraMode(.Fly)
        }

        return true
    }
}
