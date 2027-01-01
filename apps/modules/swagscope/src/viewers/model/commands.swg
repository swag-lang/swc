#global internal
#global namespace Viewers.Model

using Core, Gui

struct ModelCommands {}

impl ModelCommands
{
    const Options         = "scope.model.options"
    const RenderModes     = "scope.model.renderModes"       // Opens the menu of the render modes and of the quality levels.
    const RenderMode      = "scope.model.setRenderMode"     // Shows the picture `mode:` names.
    const Quality         = "scope.model.setQuality"        // Draws at the quality level `quality:` names.
    const Reset           = "scope.model.resetOptions"
    const Recenter        = "scope.model.resetCamera"
    const ViewLayout      = "scope.model.setViewLayout"       // Splits the frame between cameras as `layout:` names.
    const Grid            = "scope.model.grid"
    const SelectCamera    = "scope.model.camera.select"
    const ReadCameras     = "scope.model.camera.get"
    const UnrealReport    = "scope.model.unreal.report"
    const ReplayAnimation = "scope.model.animation.replay"

    const MoveCamera            = Prism.ViewCommands.MoveCamera.name
    const SetCamera             = Prism.ViewCommands.Camera.name
    const SelectVariant         = Prism.ViewCommands.SetVariant.name
    const FrameTimings          = Prism.ViewCommands.Timings.name
    const ToggleProfile         = Prism.ViewCommands.ToggleProfile.name
    const OpenProfileReport     = "scope.model.openProfileReport"
    const OpenProfileTimeline   = "scope.model.openProfileTimeline"
    const RevealProfileTimeline = "scope.model.revealProfileTimeline"
    const Animation             = "scope.model.setAnimation"
    const Diagnostic            = "scope.model.setDiagnostic"
    const LoadSky               = "scope.model.environment.load"
    const ResetSky              = "scope.model.environment.reset"
    const ForgetSkies           = "scope.model.environment.forgetRecent"
    const TextureSky            = "scope.model.environment.texture"
    const DisableSky            = "scope.model.environment.off"

    const Parameterized = [MoveCamera, SetCamera, Animation, Diagnostic, RenderMode, Quality, SelectCamera, SelectVariant, ViewLayout]
    const Switches: [?] ViewSwitch = [.EnvironmentBackground, .Grid, .Bounds, .Normals]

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
        case .Options, .RenderModes, .Reset, .Recenter, .FrameTimings, .ToggleProfile,
             .OpenProfileReport, .OpenProfileTimeline, .RevealProfileTimeline,
             .LoadSky, .ResetSky, .ForgetSkies, .ReplayAnimation:
            return true

        default: return Slice.contains(ModelCommands.Parameterized, cxt.id) or ModelCommands.switchFor(cxt.id) != null
        }
    }

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let view    = assume cast(*ModelView, unwrap cxt.wnd)
        let strings = texts()
        if cxt.id == ModelCommands.ToggleProfile
        {
            let phase  = view.view ? view.view.profileStatus().phase : Prism.SnapshotPhase.Idle
            let active = phase.canStop()
            Gui.describeCommand(evt, Prism.ViewCommands.ToggleProfile)
            evt.name          = active ? strings.cmd_StopProfiling : strings.cmd_StartProfiling
            evt.disabled      = not view.view or phase == .Stopping or phase == .Writing
            evt.icon          = view.theme().icon(active ? .Stop : .PlaybackSpeed, themeRowIconSize(view.themeMetrics()))
            evt.updatedFields |= .Disabled | .Icon
            return true
        }

        if cxt.id == ModelCommands.OpenProfileReport or
           cxt.id == ModelCommands.OpenProfileTimeline or
           cxt.id == ModelCommands.RevealProfileTimeline
        {
            let binding = cxt.id == ModelCommands.OpenProfileReport ? view.profileReportBinding() :
                          cxt.id == ModelCommands.OpenProfileTimeline ? view.openProfileTimelineBinding() : view.profileTimelineBinding()
            Gui.describeCommand(evt, binding.spec)
            evt.disabled      = binding.disabled
            evt.icon          = view.theme().icon(.OpenFile, themeRowIconSize(view.themeMetrics()))
            evt.updatedFields |= .Disabled | .Icon
            return true
        }

        if cxt.id == ModelCommands.SelectCamera or cxt.id == ModelCommands.ReplayAnimation
        {
            let binding = cxt.id == ModelCommands.SelectCamera ? view.selectCameraBinding() : view.replayAnimationBinding()
            Gui.describeCommand(evt, binding.spec)
            evt.disabled      = binding.disabled
            evt.icon          = view.theme().icon(cxt.id == ModelCommands.SelectCamera ? .FitView : .RepeatOne, themeRowIconSize(view.themeMetrics()))
            evt.updatedFields |= .Disabled | .Icon
            return true
        }

        if cxt.id == ModelCommands.LoadSky or
           cxt.id == ModelCommands.ResetSky or
           cxt.id == ModelCommands.ForgetSkies
        {
            let binding = skyCommand(view, cxt.id)
            Gui.describeCommand(evt, binding.spec)
            evt.disabled      = binding.disabled
            evt.icon          = view.theme().icon(cxt.id == ModelCommands.LoadSky ? .OpenFile : .Undo, themeRowIconSize(view.themeMetrics()))
            evt.updatedFields |= .Disabled | .Icon
            return true
        }

        if let spec = sharedCommand(cxt.id)
        {
            Gui.describeCommand(evt, deref spec)
            if cxt.id == ModelCommands.FrameTimings
            {
                evt.name = strings.cmd_FrameTimings
                evt.icon = view.theme().icon(.PlaybackSpeed, themeRowIconSize(view.themeMetrics()))
                evt.updatedFields.add(.Icon)
            }

            else if cxt.id == ModelCommands.SelectVariant
            {
                evt.name = strings.cmd_SelectVariant
                evt.icon = view.theme().icon(.Picker, themeRowIconSize(view.themeMetrics()))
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
                evt.argumentHelp = "Use playing: true to play or playing: false to pause."
                evt.argumentType = AnimationRequest
                if view.clipNames.isEmpty()
                {
                    evt.disabled      = true
                    evt.reason        = "The model has no animation clips."
                    evt.updatedFields |= .Reason
                }

            case .RenderMode:
                evt.name         = "Set Render Mode"
                evt.help         = "Show the lit model, or one part of its picture alone, at the same quality level."
                evt.argumentHelp = "Use mode: with lit, neutral, direct, directUntextured, or ao."
                evt.argumentType = RenderModeRequest

            case .Quality:
                evt.name         = "Set Render Quality"
                evt.help         = "Draw the model at another quality level, in the same render mode."
                evt.argumentHelp = "Use quality: with low, medium, high, or ultra."
                evt.argumentType = QualityRequest

            case .ViewLayout:
                evt.name         = "Set View Layout"
                evt.help         = "Show the model through one camera or through several views at once."
                evt.argumentHelp = "Use layout: with single, split, or quad."
                evt.argumentType = ViewLayoutRequest

            case .Diagnostic:
                evt.name         = "Set Model Diagnostic"
                evt.help         = "Select a diagnostic for the rendered model."
                evt.argumentHelp = "Use view: with normal, shading-normals, roughness, clusters, ao, diffuse, reflections, reflection-hits, bent-normals, motion, probes, probe-state, probe-light, probe-depth, or bvh."
                evt.argumentType = DiagnosticRequest
            }

            return true
        }

        var glyph: ThemeIcons
        if let found = ModelCommands.switchFor(cxt.id)
        {
            let option  = deref found
            let wording = switchWording(option)
            let on      = view.settings.isOn(option)
            evt.name          = wording.label
            evt.longName      = on ? wording.hide : wording.show
            evt.toolTip       = evt.longName
            evt.checked       = on
            evt.updatedFields |= .LongName | .Checked
            glyph             = wording.icon
        }
        else
        {
            switch cxt.id
            {
            case .Options:
                evt.name = appStrings().cmd_Options
                glyph    = .Options

            case .RenderModes:
                evt.name    = strings.cmd_RenderMode
                evt.toolTip = Format.toString("%: %", evt.name, renderModeLabel(view.showMode()))
                glyph       = .Eye

            case .Reset:
                evt.name = strings.cmd_ResetModelOptions
                glyph    = .Undo

            case .Recenter:
                evt.name    = strings.cmd_ResetCamera
                evt.toolTip = Format.toString(strings.ui_CameraControls, evt.name)
                evt.help    = evt.toolTip
                evt.toolTipHints.add(HintLineItem{strings.key_Move, strings.hint_Move})
                evt.toolTipHints.add(HintLineItem{"Shift ← ↑ ↓ →", strings.hint_Look})
                glyph = .FitView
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
            view.setSwitch(option, not view.settings.isOn(option))
            return true
        }

        // A command refused here is handled all the same: the window would send it back to this view.
        switch cxt.id
        {
        case .MoveCamera, .SetCamera, .SelectCamera, .SelectVariant, .ReplayAnimation: catch view.runViewCommand(cxt.id, cxt.arguments) { return true }
        case .FrameTimings:                                                            catch view.showFrameTimings() { return true }
        case .ToggleProfile:                                                           view.toggleProfile(cxt.arguments)
        case .OpenProfileReport, .OpenProfileTimeline, .RevealProfileTimeline:         catch view.runViewCommand(cxt.id, cxt.arguments) { return true }
        case .Animation:                                                               catch view.setAnimationCommand(cxt.arguments) { return true }
        case .Diagnostic:                                                              catch view.setDiagnosticCommand(cxt.arguments) { return true }
        case .Reset, .LoadSky, .ResetSky, .ForgetSkies:                                catch view.runViewCommand(cxt.id, cxt.arguments) { return true }
        case .RenderMode:                                                              catch view.setRenderModeCommand(cxt.arguments) { return true }
        case .Quality:                                                                 catch view.setQualityCommand(cxt.arguments) { return true }
        case .ViewLayout:                                                              catch view.setViewLayoutCommand(cxt.arguments) { return true }
        case .Options:                                                                 view.showOptions()
        case .RenderModes:                                                             view.showRenderModeMenu()
        case .Recenter:                                                                view.resetCamera()
        }

        return true
    }
}

func skyCommand(view: *ModelView, id: WndId)->Commands.Binding
    where result from view or id
{
    let strings = texts()
    if id == ModelCommands.LoadSky
    {
        return {
            spec: {name: id, title: strings.cmd_LoadSky, description: "Use a Radiance HDR or OpenEXR panorama to light the model.",
                   argumentHelp: "Use file: with the panorama path, or omit it to choose a file.", argumentType: SkyRequest},
            disabled: not view.view or view.skyLoad.started,
            invoke: func|view|(_, arguments, _) fail { try view.loadSkyCommand(arguments) }}
    }

    if id == ModelCommands.ForgetSkies
    {
        return {
            spec: {name: id, title: strings.cmd_ForgetSkies, description: "Empty the list of recent HDR skies. The sky in use stays."},
            disabled: g_ModelMemory.recentSkies.isEmpty(),
            invoke: func|view|(_, _, _) fail { view.forgetSkies() }}
    }

    return {
        spec: {name: id, title: strings.cmd_ResetSky, description: "Select the sky of the model, or the built-in one when it has none."},
        disabled: not view.view or
                  (view.settings.environmentBackground and
                   not view.settings.solarSky and
                   view.skyPath.isEmpty() and
                   not view.skyLoad.started),
        invoke: func|view|(_, _, _) fail { try view.resetSky() }}
}

private func sharedCommand(id: WndId)->maybe *const Commands.Spec
{
    const specs = [Prism.ViewCommands.Camera, Prism.ViewCommands.MoveCamera, Prism.ViewCommands.Timings, Prism.ViewCommands.SetVariant]
    for ref spec in specs where spec.name == id
    {
        return spec
    }

    return null
}
