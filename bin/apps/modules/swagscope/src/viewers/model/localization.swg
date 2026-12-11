#global internal
#global namespace Viewers.Model

using Core, Gui

// Visible strings of the 3D model viewer.
struct Texts
{
    ui_Name:     string = "3D model"
    ui_Identity: string = "% triangles, % meshes, % nodes"     // Size of the scene: triangle, mesh and node counts.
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
