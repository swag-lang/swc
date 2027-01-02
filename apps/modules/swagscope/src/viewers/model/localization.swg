#global internal
#global namespace Viewers.Model

using Core, Gui

// Visible strings of the 3D model viewer.
struct Texts
{
    ui_Name:                       string = "3D model"
    ui_Identity:                   string = "% triangles, % meshes, % nodes"      // Size of the scene: triangle, mesh and node counts.
    ui_ReadingActors:              string = "Placing the actors of the map: % of %"                    // Opening a map: actors placed, actors in the map.
    ui_ReadingMeshes:              string = "Reading the meshes: % read, % actors of % placed"         // Opening a map: meshes read, actors placed, actors in the map.
    ui_PreparingModel:             string = "Preparing the scene"                                      // The file is read; its summary is being prepared.
    ui_PointCount:                 string = "% points"                            // Points drawn beside the triangles: their count.
    ui_LineCount:                  string = "% lines"                             // Line segments drawn beside the triangles: their count.
    ui_SkippedPrimitives:          string = "% curves and surfaces not shown"     // What the file holds that the view cannot draw: their count.
    ui_OmittedUnrealComponents:    string = "% Unreal components not shown"    // Components of the map that could not be placed.
    ui_ImportNotices:              string = "% import notices"                 // What the importer says the view lacks or replaces: their count.
    ui_Views:                      string = "Views"
    ui_ViewFront:                  string = "Front"
    ui_ViewBack:                   string = "Back"
    ui_ViewLeft:                   string = "Left"
    ui_ViewRight:                  string = "Right"
    ui_ViewTop:                    string = "Top"
    ui_ViewBottom:                 string = "Bottom"
    ui_ViewIsometric:              string = "Isometric"
    ui_Orthographic:               string = "Orthographic"
    ui_Perspective:                string = "Perspective"
    ui_MissingUnrealMeshes:        string = "% unresolved Unreal mesh references"
    ui_SubstituteUnrealMeshes:     string = "% Unreal mesh references with substitute geometry"
    ui_MissingUnrealMaterials:    string = "% unresolved Unreal material or texture references"
    ui_Grid:                       string = "Grid"
    cmd_ShowGrid:                  string = "Show Grid"
    cmd_HideGrid:                  string = "Hide Grid"
    ui_EnvironmentBackground:      string = "Sky"
    ui_Exposure:                   string = "Exposure"
    ui_ExposureStops:              string = "% EV"      // Exposure compensation in stops, zero or below.
    ui_ExposureRaised:             string = "+% EV"     // Exposure compensation in stops, above zero.
    ui_EnvironmentRotation:        string = "Rotation"
    ui_SolarTime:                  string = "Solar Time"
    ui_ProceduralSky:              string = "Procedural"
    ui_TextureSky:                 string = "Texture"
    ui_Panorama:                   string = "Panorama"
    ui_SkyFiles:                   string = "HDR Panoramas"
    ui_SkyLoadFailed:              string = "Cannot Load HDR Sky"
    cmd_LoadSky:                   string = "Load HDR Sky..."
    cmd_ResetSky:                  string = "Use Built-in HDR Sky"
    cmd_ForgetSkies:               string = "Forget Recent Skies"
    ui_Sky:                        string = "Sky"
    ui_BuiltInSky:                 string = "Kiara at dawn (Built-in)"     // The HDR sky Scope ships, named in the light options.
    ui_ModelSky:                   string = "Model sky"     // The environment a model brings, named in the light options.
    ui_RecentSkies:                string = "Recent"        // Heading of the HDR skies chosen lately.
    ui_SkyNotFound:                string = "Not found"     // Detail of a recent sky whose file is gone.
    ui_CameraControls:             string = "% · Left drag to orbit · Right drag to look · Middle drag to pan · Scroll to zoom at the pointer"
    key_Move:                      string = "W A S D, ← ↑ ↓ →"     // Keys that move the camera.
    hint_Move:                     string = "move"                 // What the movement keys do.
    hint_Look:                     string = "look around"          // What the arrows held with Shift do.
    cmd_ResetCamera:               string = "Recenter Camera"
    cmd_SelectCamera:              string = "Select Camera"
    cmd_ReadCameras:               string = "List Cameras"
    cmd_UnrealReport:              string = "Unreal Import Report"
    cmd_ImportNotices:             string = "Import Notices"
    ui_Camera:                     string = "Camera"
    ui_FreeCamera:                 string = "Free Camera"
    ui_CameraNumber:               string = "Camera %"     // Camera without a name.
    cmd_SelectVariant:             string = "Select Material Variant"
    ui_Variant:                    string = "Materials"     // Page and choices of the material variants of a scene.
    ui_OwnMaterials:               string = "Default"       // The materials a scene shows without a variant.
    ui_VariantNumber:              string = "Variant %"     // Material variant without a name.
    cmd_FrameTimings:              string = "Frame Timings"
    cmd_StartProfiling:            string = "Start Profiling"
    cmd_StopProfiling:             string = "Stop Profiling"
    cmd_OpenProfileReport:         string = "Open Last Profile Report"
    ui_OpenProfileReportHelp:      string = "Open the latest profile report for this view in a new tab."
    cmd_OpenProfileTimeline:       string = "Open Last Performance Trace"
    ui_OpenProfileTimelineHelp:    string = "Open the saved timeline in Swag Scope."
    cmd_RevealProfileTimeline:     string = "Show Last Perfetto Trace"
    ui_RevealProfileTimelineHelp:  string = "Select the saved trace in the file manager so it can be opened in Perfetto."
    ui_ProfileSaved:               string = "Profile saved"
    ui_ProfileFailed:              string = "Could not capture a profile"
    cmd_ShowSettings:              string = "Model Settings"
    cmd_ChangeSettings:            string = "Change Model Settings"
    ui_FrameTimingCpu:             string = "CPU %{f1} ms"
    ui_FrameTimingGpu:             string = "CPU %{f1} ms · GPU %{f1} ms"
    ui_FrameTimingWaiting:         string = "Waiting for a measured frame."
    cmd_CleanRender:               string = "Clean Render"
    ui_ViewSettingsReset:          string = "View settings reset."
    ui_Degrees:                    string = "%°"     // An angle in degrees.
    ui_Animation:                  string = "Animation"
    cmd_ReplayAnimation:           string = "Replay Animation"
    ui_Play:                       string = "Play"
    ui_Clip:                       string = "Clip"
    ui_ClipNumber:                 string = "Clip %"     // Clip without a name, with its position from 1.
    ui_Shaded:                     string = "Shaded"
    cmd_RenderMode:                string = "Render Mode"     // Tooltip of the button that opens the menu of the render modes.
    ui_NaturalLighting:            string = "Normal Lighting"
    ui_NeutralLighting:            string = "Neutral Lighting"
    ui_DirectLight:                string = "Direct Light"
    ui_DirectLightUntextured:      string = "Direct Light, Untextured"
    ui_AmbientOcclusion:           string = "Ambient Occlusion (AO)"
    ui_IndirectDiffuse:            string = "Indirect Diffuse Lighting"
    ui_Reflections:                string = "Screen-Space Reflections"
    ui_ReflectionHits:             string = "Reflection Coverage"
    ui_ShadingNormals:             string = "Shading Normals"
    ui_BentNormals:                string = "Bent Normals"
    ui_Clusters:                   string = "Mesh clusters"
    ui_Roughness:                  string = "Roughness"
    ui_MotionVectors:              string = "Motion Vectors"
    ui_GraphicsUnavailable:        string = "Unavailable on this graphics device."
    ui_Light:                      string = "Lighting"
    ui_Inspect:                    string = "Inspect"                 // Page of what the model shows: its shading, a property of its surfaces, its bounds and normals.
    ui_Diagnostic:                 string = "Renderer Diagnostic"     // Family of the lens commands that show a buffer of the renderer.
    ui_ViewOptions:                string = "Current 3D View"         // Section of the options page with the renderer settings of the model shown.
    ui_RendererOptions:            string = "Renderer Options"        // Row of the viewer's options that opens every renderer setting.
    ui_RenderQuality:              string = "Render Quality"
    ui_QualityLevel:               string = "% Quality"     // One quality level in the menu of the render modes.
    ui_QualityLow:                 string = "Low"
    ui_QualityMedium:              string = "Medium"
    ui_QualityHigh:                string = "High"
    ui_QualityUltraHigh:           string = "Ultra High"
    ui_QualityReference:           string = "Reference"
    ui_ProbeState:                 string = "Probe State"
    ui_ProbeLight:                 string = "Probe Lighting"
    ui_ProbeIrradianceAtlas:       string = "Probe Irradiance Atlas"
    ui_ProbeVisibilityAtlas:       string = "Probe Distance Atlas"
    ui_InstanceBvh:                string = "Software Instance BVH"
    ui_Off:                        string = "Off"      // Summary of a page whose drawings are all hidden.
    ui_SwitchesOn:                 string = "% on"     // Summary of a page: how many of its drawings are shown.
    cmd_ShowEnvironmentBackground: string = "Show Sky"
    cmd_HideEnvironmentBackground: string = "Hide Sky"
    cmd_IncreaseExposure:          string = "Increase Exposure"
    cmd_DecreaseExposure:          string = "Decrease Exposure"
    cmd_TurnEnvironmentLeft:       string = "Turn Environment Left"
    cmd_TurnEnvironmentRight:      string = "Turn Environment Right"
    cmd_EnableSolarSky:            string = "Use Procedural Sky"
    cmd_EnableTextureSky:          string = "Use Texture Sky"
    cmd_DisableSky:                string = "Turn Sky Off"
    cmd_SingleView:                string = "Views: Single"
    cmd_SplitViews:                string = "Views: Camera and Top"
    cmd_QuadViews:                 string = "Views: Camera, Top, Front, Right"
    cmd_EarlierSolarTime:          string = "Set Earlier Solar Time"
    cmd_LaterSolarTime:            string = "Set Later Solar Time"
    ui_Bounds:                     string = "Bounds"
    ui_Normals:                    string = "Normals"
    cmd_ShowBounds:                string = "Show Bounds"
    cmd_HideBounds:                string = "Hide Bounds"
    cmd_ShowNormals:               string = "Show Normals"
    cmd_HideNormals:               string = "Hide Normals"
}

private const FrenchStringsName = "lang/fr/scope.model.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.model.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.model")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}

// Returns `count` in full below ten thousand, then with three digits and the unit K, M, G or T.
//
// The digits are cut, not rounded: 999 999 reads 999 K, never 1000 K.
func shortCount(count: u64)->String
{
    if count < 10_000
    {
        return Format.toString("%", count)
    }

    var unit  = 1_u64
    var index = 0_u64
    let units = ["", "K", "M", "G", "T"]
    while count / unit >= 1000 and index + 1 < units.count
    {
        unit  *= 1000
        index += 1
    }

    // One or two digits of the fraction complete the three digits.
    let whole = count / unit
    let rest  = count % unit
    if whole >= 100
    {
        return Format.toString("% %", whole, units[index])
    }

    if whole >= 10
    {
        return Format.toString("%.% %", whole, rest / (unit / 10), units[index])
    }

    let hundredths = rest / (unit / 100)
    var result     = Format.toString("%.%", whole, hundredths / 10)
    result += Format.toString("% %", hundredths % 10, units[index])
    return result
}
