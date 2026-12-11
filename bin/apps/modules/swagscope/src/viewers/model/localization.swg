#global internal
#global namespace Viewers.Model

using Core, Gui

// Visible strings of the 3D model viewer.
struct Texts
{
    ui_Name:                  string = "3D model"
    ui_Identity:              string = "% triangles, % meshes, % nodes"     // Size of the scene: triangle, mesh and node counts.
    ui_Grid:                  string = "Grid"
    ui_GridCellSize:          string = "Grid Cell"
    ui_GridCellAuto:          string = "Auto (%)"     // Cell size that follows the scene, with its current value.
    ui_GridMajorEvery:        string = "Cells per Major Cell"
    cmd_ShowGrid:             string = "Show Grid"
    cmd_HideGrid:             string = "Hide Grid"
    ui_EnvironmentBackground: string = "Environment Background"
    ui_Exposure:              string = "Exposure"
    ui_ExposureStops:         string = "% EV"     // Exposure compensation in stops, zero or below.
    ui_ExposureRaised:        string = "+% EV"     // Exposure compensation in stops, above zero.
    ui_EnvironmentRotation:   string = "Environment Rotation"
    ui_Degrees:               string = "%°"     // An angle in degrees.
    ui_Animation:             string = "Animation"
    ui_Clip:                  string = "Clip"
    ui_ClipNumber:            string = "Clip %"     // Clip without a name, with its position from 1.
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
