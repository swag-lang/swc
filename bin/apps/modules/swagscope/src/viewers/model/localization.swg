#global internal
#global namespace Viewers.Model

using Core, Gui

// Visible strings of the 3D model viewer.
struct Texts
{
    ui_Name:                       string = "3D model"
    ui_Identity:                   string = "% triangles, % meshes, % nodes"     // Size of the scene: triangle, mesh and node counts.
    ui_Grid:                       string = "Grid"
    ui_GridCellSize:               string = "Grid Cell"
    ui_GridCellAuto:               string = "Auto"     // Cell size that follows the scene.
    ui_GridMajorEvery:             string = "Major Cell"
    cmd_ShowGrid:                  string = "Show Grid"
    cmd_HideGrid:                  string = "Hide Grid"
    ui_EnvironmentBackground:      string = "Environment Background"
    ui_Exposure:                   string = "Exposure"
    ui_ExposureStops:              string = "% EV"      // Exposure compensation in stops, zero or below.
    ui_ExposureRaised:             string = "+% EV"     // Exposure compensation in stops, above zero.
    ui_EnvironmentRotation:        string = "Rotation"
    ui_SolarTime:                  string = "Solar Time"
    ui_LightingMode:               string = "Lighting Mode"
    ui_Daylight:                   string = "Daylight"
    ui_DaylightDetail:             string = "Physical sky and sun at the chosen time."
    ui_SceneLighting:              string = "Scene Lighting"
    ui_SceneLightingDetail:        string = "Lights authored in the scene, or studio lighting when it has none."
    ui_NeutralLightingDetail:      string = "Even lighting for inspecting geometry. Uses rasterization."
    ui_Camera:                     string = "Mouse Navigation"
    ui_CursorOrbit:                string = "Orbit at Pointer"
    ui_FlyCamera:                  string = "First Person"
    ui_OrbitCameraDetail:          string = "Drag to orbit and scroll to zoom at the pointer."
    ui_FlyCameraDetail:            string = "Drag to look and scroll to move forward or back."
    ui_KeyboardNavigation:        string = "WASD or arrows to move · Shift + arrows to orbit"
    cmd_MouseNavigation:           string = "Mouse Navigation…"
    ui_MouseNavigationHint:        string = "Mouse Navigation · %"
    ui_EnableDebugForGrid:         string = "Enable Debug Display to show the grid"
    cmd_ResetCamera:                string = "Recenter Camera"
    cmd_ResetModelOptions:          string = "Reset View to Defaults"
    ui_Degrees:                    string = "%°"     // An angle in degrees.
    ui_Animation:                  string = "Animation"
    ui_Play:                       string = "Play"
    ui_Clip:                       string = "Clip"
    ui_ClipNumber:                 string = "Clip %"     // Clip without a name, with its position from 1.
    ui_RenderMode:                 string = "Render View"
    ui_Shaded:                     string = "Shaded"
    ui_NaturalLighting:            string = "Natural Lighting"
    ui_NeutralLighting:            string = "Neutral Lighting"
    ui_AmbientOcclusion:           string = "Ambient Occlusion (AO)"
    ui_IndirectDiffuse:             string = "Indirect Diffuse Lighting"
    ui_Reflections:                 string = "Screen-Space Reflections"
    ui_ReflectionHits:              string = "Reflection Coverage"
    ui_ShadingNormals:              string = "Shading Normals"
    ui_BentNormals:                 string = "Bent Normals"
    ui_Roughness:                   string = "Roughness"
    ui_MotionVectors:               string = "Motion Vectors"
    ui_RenderEngine:                string = "Render Engine"
    ui_Raster:                     string = "Rasterization"
    ui_RasterDetail:               string = "Interactive 3D and animation."
    ui_PathTraced:                 string = "Path Tracing"
    ui_PathTracedDetail:           string = "Experimental progressive rendering."
    ui_GraphicsUnavailable:        string = "Unavailable on this graphics device."
    ui_RasterOnly:                 string = "Rasterization Only"
    cmd_UseRaster:                 string = "Use Rasterization"
    cmd_UsePathTracing:            string = "Use Path Tracing"
    ui_Light:                      string = "Lighting"
    ui_Display:                    string = "Display"
    ui_Debug:                      string = "Debug"
    ui_Performance:                string = "Performance"     // Page of what the drawing costs.
    ui_RenderQuality:              string = "Raster Quality"
    ui_QualityLow:                 string = "Low"
    ui_QualityMedium:              string = "Medium"
    ui_QualityHigh:                string = "High"
    ui_QualityUltraHigh:           string = "Ultra High"
    ui_RenderDiagnostics:          string = "Probes and BVH"
    ui_ProbeState:                 string = "Probe State"
    ui_ProbeStateLegend:           string = "Blue fresh, orange warming up, green ready, red inactive"
    ui_ProbeLight:                 string = "Probe Lighting"
    ui_ProbeIrradianceAtlas:       string = "Probe Irradiance Atlas"
    ui_ProbeVisibilityAtlas:       string = "Probe Distance Atlas"
    ui_InstanceBvh:                string = "Software Instance BVH"
    ui_InstanceBvhLegend:          string = "Blue branches, green leaves"
    ui_Off:                        string = "Off"             // Summary of a page whose drawings are all hidden.
    ui_SwitchesOn:                 string = "% on"            // Summary of a page: how many of its drawings are shown.
    cmd_ShowEnvironmentBackground: string = "Show Environment Background"
    cmd_HideEnvironmentBackground: string = "Hide Environment Background"
    cmd_IncreaseExposure:          string = "Increase Exposure"
    cmd_DecreaseExposure:          string = "Decrease Exposure"
    cmd_TurnEnvironmentLeft:       string = "Turn Environment Left"
    cmd_TurnEnvironmentRight:      string = "Turn Environment Right"
    cmd_EnableSolarSky:            string = "Enable Physical Sky"
    cmd_RestoreSceneLighting:      string = "Restore Scene Lighting"
    cmd_EarlierSolarTime:          string = "Set Earlier Solar Time"
    cmd_LaterSolarTime:            string = "Set Later Solar Time"
    ui_Bounds:                     string = "Bounds"
    ui_Normals:                    string = "Normals"
    ui_Wireframe:                  string = "Wireframe"
    cmd_ShowBounds:                string = "Show Bounds"
    cmd_HideBounds:                string = "Hide Bounds"
    cmd_ShowNormals:               string = "Show Normals"
    cmd_HideNormals:               string = "Hide Normals"
    cmd_ShowWireframe:             string = "Show Wireframe"
    cmd_HideWireframe:             string = "Hide Wireframe"
    ui_FrameRate:                  string = "Frame Rate"
    cmd_ShowFrameRate:             string = "Show Frame Rate"
    cmd_HideFrameRate:             string = "Hide Frame Rate"
    ui_DebugDisplay:               string = "Debug Display"
    cmd_ShowDebugDisplay:          string = "Show Debug Display"
    cmd_HideDebugDisplay:          string = "Hide Debug Display"
    ui_ModeLabel:                  string = "Mode Label"
    cmd_ShowModeLabel:             string = "Show Mode Label"
    cmd_HideModeLabel:             string = "Hide Mode Label"
    ui_DebugLog:                   string = "Debug Log"
    cmd_ShowDebugLog:              string = "Show Debug Log"
    cmd_HideDebugLog:              string = "Hide Debug Log"
    hud_FrameRate:                 string = "% FPS | CPU % ms | GPU % ms"
    mode_Wireframe:                string = "Wireframe"
    mode_Bounds:                   string = "Bounds"
    mode_Paused:                   string = "Paused"
    log_PreparingModel:            string = "Preparing model"
    log_CompilingShaders:          string = "Compiling shaders"
    log_BakingEnvironment:         string = "Baking lighting"
    log_CookingMeshes:             string = "Preparing mesh detail levels"
    log_CookingTextures:           string = "Preparing texture detail levels"
    log_ModelReady:                string = "Model ready"
    log_PreparationTime:           string = "First frame in % ms after import"
}

private const FrenchStringsName = "lang/fr/scope.model.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.model.tweak")

private var g_Texts: Texts

func texts()->*const Texts => ref g_Texts

func registerTexts(app: *Application)
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.model")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
