#global internal
#global namespace Viewers.IniTree

using Core, Gui

struct Texts
{
    ui_Reading:     string = "Reading INI…"
    ui_Empty:       string = "No sections or keys."
    ui_Section:     string = "INI Section"
    ui_Key:         string = "INI Key"
    ui_Value:       string = "Recorded Value"
    ui_EmptyValue:  string = "(empty)"
    ui_CopyKey:     string = "Copy INI Key"
    ui_CopyValue:   string = "Copy INI Value"
    ui_Unsupported: string = "An outline is unavailable for this INI syntax. The source remains available in Code."
    ui_ByteLimit:   string = "The INI outline supports files up to 1 MiB."
    ui_RowLimit:    string = "This INI file exceeds the outline limit."
    ui_Changed:     string = "The INI file changed. Reopen it to inspect the current source."
}

private const FrenchStringsName = "lang/fr/scope.ini.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.ini.tweak")

private var g_Texts: Texts

func texts()->*const Texts => ref g_Texts

func registerTexts(app: *Application)
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.ini")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
