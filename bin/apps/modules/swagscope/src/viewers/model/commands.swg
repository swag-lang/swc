#global internal
#global namespace Viewers.Model

using Core, Gui

struct ModelCommands {}

impl ModelCommands
{
    const Options  = "scope.model.options"
    const Reset    = "scope.model.resetOptions"
    const Recenter = "scope.model.resetCamera"
    const Grid     = "scope.model.grid"

    const MoveCamera   = Prism.ViewCommands.MoveCamera.name
    const SetCamera    = Prism.ViewCommands.Camera.name
    const FrameTimings = Prism.ViewCommands.Timings.name
    const Animation    = "scope.model.setAnimation"
    const Diagnostic   = "scope.model.setDiagnostic"

    const Parameterized = [MoveCamera, SetCamera, Animation, Diagnostic]
    const Switches: [?] ViewSwitch = [.EnvironmentBackground, .Grid, .Bounds, .Normals,
                                      .Wireframe, .DebugDisplay]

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
        case .Options, .Reset, .Recenter, .FrameTimings: return true
        default: return Slice.contains(ModelCommands.Parameterized, cxt.id) or ModelCommands.switchFor(cxt.id) != null
        }
    }

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let view    = assume cast(*ModelView, unwrap cxt.wnd)
        let strings = texts()
        if let spec = sharedCommand(cxt.id)
        {
            Gui.describeCommand(evt, deref spec)
            if cxt.id == ModelCommands.FrameTimings
            {
                evt.name = strings.cmd_FrameTimings
                evt.icon = view.theme().icon(.PlaybackSpeed, themeRowIconSize(view.themeMetrics()))
                evt.updatedFields.add(.Icon)
            }

            evt.disabled      = view.paintedFrames == 0
            evt.updatedFields |= .Disabled
            return true
        }

        if Slice.contains(ModelCommands.Parameterized, cxt.id)
        {
            evt.disabled         = view.paintedFrames == 0
            evt.argumentRequired = true
            evt.updatedFields    |= .Name | .Disabled
            switch cxt.id
            {
            case .Animation:
                evt.name         = "Set Model Animation"
                evt.help         = "Play or pause the active model animation."
                evt.argumentHelp = "Use --playing=true to play or --playing=false to pause."
                if view.clipNames.isEmpty()
                {
                    evt.disabled      = true
                    evt.reason        = "The model has no animation clips."
                    evt.updatedFields |= .Reason
                }

            case .Diagnostic:
                evt.name         = "Set Model Diagnostic"
                evt.help         = "Select a diagnostic for the rendered model."
                evt.argumentHelp = "Use --view with normal, probes, probe-state, probe-light, probe-depth, bvh, diffuse, ao, reflections, motion, direct, or unshadowed."
            }

            return true
        }

        var glyph: ThemeIcons
        if let found = ModelCommands.switchFor(cxt.id)
        {
            let option   = deref found
            let wording  = switchWording(option)
            let disabled = option == .Grid and not view.canShowGrid()
            evt.name          = wording.label
            evt.longName      = view.settings.isOn(option) and not disabled ? wording.hide : wording.show
            evt.toolTip       = evt.longName
            evt.checked       = view.settings.isOn(option) and not disabled
            evt.disabled      = disabled
            evt.updatedFields |= .LongName | .Checked | .Disabled
            if disabled
            {
                evt.reason        = strings.ui_EnableDebugForGrid
                evt.toolTip       = evt.reason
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
                glyph    = .Settings

            case .Reset:
                evt.name = strings.cmd_ResetModelOptions
                glyph    = .Undo

            case .Recenter:
                evt.name    = strings.cmd_ResetCamera
                evt.toolTip = Format.toString("%\n%", Format.toString(strings.ui_CameraControls, evt.name), strings.ui_KeyboardNavigation)
                evt.help    = evt.toolTip
                glyph       = .FitView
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
        case .MoveCamera, .SetCamera: catch view.runViewCommand(cxt.id, cxt.arguments) { return false }
        case .FrameTimings: catch view.showFrameTimings() { return false }
        case .Animation:    catch view.setAnimationCommand(cxt.arguments) { return false }
        case .Diagnostic:   catch view.setDiagnosticCommand(cxt.arguments) { return false }
        case .Options:      view.showOptions()
        case .Reset:        view.resetOptions()
        case .Recenter:     view.resetCamera()
        }

        return true
    }
}

private func sharedCommand(id: WndId)->maybe *const Commands.Spec
{
    const specs = [Prism.ViewCommands.Camera, Prism.ViewCommands.MoveCamera, Prism.ViewCommands.Timings]
    for ref spec in specs where spec.name == id
    {
        return spec
    }

    return null
}
