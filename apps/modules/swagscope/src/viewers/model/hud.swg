#global internal
#global namespace Viewers.Model

using Core, Gui

// Settings the badges of the HUD name, as `prism.view.configure restore:` returns them to their
// factory value. `all` returns every one of them.
const RestoreLighting   = "lighting"
const RestoreView       = "view"
const RestoreDiagnostic = "diagnostic"
const RestoreExposure   = "exposure"
const RestoreRotation   = "rotation"
const RestoreSky        = "sky"
const RestoreGather     = "gather"
const RestoreShadows    = "shadows"
const RestoreIndirect   = "indirect"
const RestoreAll        = "all"

// Returns the name `restore:` gives to the switch `option`.
func switchRestoreKey(option: ViewSwitch)->string
{
    switch option
    {
    case .EnvironmentBackground: return "background"
    case .Grid:      return "grid"
    case .Bounds:    return "bounds"
    case .Normals:   return "normals"
    }
}

// Returns how the HUD names `view`, one of the screen-space views.
private func hudViewLabel(view: Prism.ScreenSpaceDebugView)->string
{
    switch view
    {
    case .None:             return HudTexts.ui_NaturalLighting
    case .AmbientOcclusion: return HudTexts.ui_AmbientOcclusion
    case .IndirectDiffuse:  return HudTexts.ui_IndirectDiffuse
    case .Reflections:      return HudTexts.ui_Reflections
    case .ReflectionHits:   return HudTexts.ui_ReflectionHits
    case .Normals:          return HudTexts.ui_ShadingNormals
    case .BentNormals:      return HudTexts.ui_BentNormals
    case .Roughness:        return HudTexts.ui_Roughness
    case .Clusters:         return HudTexts.ui_Clusters
    case .MotionVectors:    return HudTexts.ui_MotionVectors
    }
}

// Returns how the HUD names the switch `option`.
private func hudSwitchLabel(option: ViewSwitch)->string
{
    switch option
    {
    case .EnvironmentBackground: return "Sky"
    case .Grid:      return HudTexts.ui_Grid
    case .Bounds:    return HudTexts.ui_Bounds
    case .Normals:   return "Normal vectors"
    }
}

// The badges over the model: each way the picture differs from the factory settings, with a
// close mark that returns that setting alone, and a link that returns them all.
impl ModelView
{
    // Lists in `.badges` how the picture differs from the factory settings: what an inspection
    // draws first, then the settings of the look.
    mtd collectBadges()
        where ends .badges
    {
        .badges.clear()
        if .settings.mode != .Lit and .renderView() == .None
        {
            .addBadge(RestoreLighting, .settings.mode.displayName())
        }

        let view = .renderView()
        if view != .None
        {
            .addBadge(RestoreView, hudViewLabel(view))
        }

        let diagnostic = .diagnostic()
        if diagnostic.screen == .None and diagnostic.name != Diagnostics[0].name
        {
            .addBadge(RestoreDiagnostic, "Diagnostic", diagnostic.name)
        }

        // A command can choose these views of the probes without the controls of the viewer.
        let gather = .prism.screenSpace.diffuse.finalGather.diagnosticName()
        if gather.count
        {
            .addBadge(RestoreGather, "Diagnostic", gather)
        }

        for option in [ViewSwitch.Normals, .Bounds, .Grid] where .settings.isOn(option)
        {
            let command = option == .Grid ? ModelCommands.Grid :
                          option == .Bounds ? "prism.view.overlay.bounds.toggle" :
                          "prism.view.overlay.normals.toggle"
            .addBadge(switchRestoreKey(option), hudSwitchLabel(option), command: command)
        }

        let factory = .prism.defaults()
        if .prism.shadows.enabled != factory.shadows.enabled
        {
            .addBadge(RestoreShadows, "Shadows", .prism.shadows.enabled ? "On" : HudTexts.ui_Off, .Setting)
        }

        if .prism.globalIllumination.enabled != factory.globalIllumination.enabled
        {
            .addBadge(RestoreIndirect, "Global illumination", .prism.globalIllumination.enabled ? "On" : HudTexts.ui_Off, .Setting)
        }

        let mode = .lightingMode()
        if .settings.environmentBackground and .settings.solarSky
        {
            .addBadge(RestoreSky, HudTexts.ui_ProceduralSky, solarTimeText(.settings.solarMinute), .Setting)
        }

        if mode != .Neutral and .settings.exposureStops != 0
        {
            let stops = .settings.exposureStops
            .addBadge(RestoreExposure, HudTexts.ui_Exposure, Format.toString(stops > 0 ? HudTexts.ui_ExposureRaised : HudTexts.ui_ExposureStops, stops), .Setting)
        }

        if .settings.environmentBackground
        {
            if not .settings.solarSky and .settings.environmentRotation != 0
            {
                .addBadge(RestoreRotation, "Sky rotation", Format.toString("% deg", .settings.environmentRotation), .Setting)
            }

            if not .skyPath.isEmpty() and not .settings.solarSky
            {
                .addBadge(RestoreSky, "Sky", Path.fileName(.skyPath) orelse .skyPath, .Setting)
            }
        }
        else
        {
            .addBadge(switchRestoreKey(.EnvironmentBackground), hudSwitchLabel(.EnvironmentBackground), HudTexts.ui_Off, .Setting,
                      command: "prism.view.environment.background.toggle")
        }
    }

    private mtd addBadge(key, label: string, value: string = "", tone = Prism.DebugDraw.HudBadgeTone.Inspection, command: string = "")
    {
        .badges.add({key: String.from(key), label: String.from(label), value: String.from(value),
                     command: String.from(command), shortcut: .keyShortcutName(command), tone: tone})
    }

    // Returns `setting`, a badge of the HUD, to its factory value. See `collectBadges`.
    mtd restore(setting: string)
    {
        switch setting
        {
        case RestoreAll:
            .resetRendering()

        case RestoreLighting:
            .useNormalLighting()

        case RestoreView:
            .setRenderView(.None)

        case RestoreDiagnostic:
            catch .showDiagnostic(Diagnostics[0])

        case RestoreGather:
            .prism.screenSpace.diffuse.finalGather = .prism.defaults().screenSpace.diffuse.finalGather
            .prism.apply()

        case RestoreShadows:
            .prism.shadows.enabled = .prism.defaults().shadows.enabled
            .prism.apply()

        case RestoreIndirect:
            .prism.globalIllumination.enabled = .prism.defaults().globalIllumination.enabled
            .prism.apply()

        case RestoreExposure:
            .settings.exposureStops = 0
            .gridChanged()

        case RestoreRotation:
            .settings.environmentRotation = 0
            .gridChanged()

        case RestoreSky:
            catch .resetSky()

        default:
            for option in ModelCommands.Switches where switchRestoreKey(option) == setting
            {
                .setSwitch(option, option == .EnvironmentBackground)
            }
        }
    }

    // Returns the close mark or link of the HUD at `position`, in logical pixels of the view.
    mtd hudTargetAt(position: Math.Point)->Prism.DebugDraw.HudTarget
    {
        if not .view
        {
            return {}
        }

        let density = .surface ? .surface.dpiScale : 1
        return .view.hudTarget(position.x * density, position.y * density)
    }

    // Follows the pointer over the HUD, which highlights the close mark or link under it.
    mtd pointHud(position: Math.Point)
    {
        if not .view
        {
            return
        }

        let density = .surface ? .surface.dpiScale : 1
        .view.setHudPointer(position.x * density, position.y * density)
        let target = .hudTargetAt(position)
        if target != .hudHover
        {
            .hudHover = target
            .stale    = true
            .invalidate()
        }
    }

    // Takes the pointer away from the HUD.
    mtd leaveHud()
    {
        if not .view
        {
            return
        }

        .view.clearHudPointer()
        if .hudHover.kind != .None
        {
            .hudHover = {}
            .stale    = true
            .invalidate()
        }
    }

    // Acts on the close mark or link of the HUD at `position`, and reports whether there was one.
    mtd clickHud(position: Math.Point)->bool
    {
        let target = .hudTargetAt(position)
        switch target.kind
        {
        case .None:
            return false

        case .Badge:
            .sendCommand!{ModelTuningOptions}(ModelTuning, {restore: target.key})

        case .ResetBadges:
            .sendCommand!{ModelTuningOptions}(ModelTuning, {restore: RestoreAll})

        case .Warning:
            .view!.closeHudWarning(target.key)

        case .Message:
            if target.key == ModelCommands.ToggleProfile
            {
                .sendCommand!{Prism.ToggleProfileArguments}(ModelCommands.ToggleProfile, {stop: true})
            }
            else
            {
                .view!.dismissHudMessage(target.id)
            }
        }

        .stale = true
        .invalidate()
        return true
    }
}
