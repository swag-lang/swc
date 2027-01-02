#global internal
#global namespace Viewers.JsonTree

using Core, Gui

struct Texts
{
    ui_Structure:   string = "JSON Structure"
    ui_Preparing:   string = "Reading JSON"
    ui_Pointer:     string = "JSON Pointer"
    ui_Root:        string = "Root"
    ui_CopyPointer: string = "Copy JSON Pointer"
    ui_CopyValue:   string = "Copy JSON Value"
    ui_ByteLimit:   string = "The JSON structure is available for files up to 1 MiB."
    ui_Incomplete:  string = "Scope could not read the entire JSON file."
    ui_Filter:           string = "Filter keys and values"
    ui_FilterTree:       string = "Filter JSON Tree"
    ui_RevealPointer:    string = "Reveal JSON Pointer"
    ui_NoMatch:          string = "No keys or values match."
    ui_PointerInvalid:   string = "A JSON Pointer is empty or starts with '/'."
    ui_PointerMissing:   string = "No value at this JSON Pointer."
    ui_PointerAmbiguous: string = "% values share this pointer. The first one is selected."
}

private const FrenchStringsName = "lang/fr/scope.json.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.json.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.json")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
