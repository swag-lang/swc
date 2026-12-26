#global internal
#global namespace Viewers.IniTree

using Core, Gui

struct Texts
{
    ui_Reading:     string = "Reading INI"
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

    ui_PropReading:     string = "Reading Java Properties"
    ui_PropEmpty:       string = "No properties."
    ui_PropKey:         string = "Property Key"
    ui_PropValue:       string = "Decoded Value"
    ui_PropSource:      string = "Source Value"
    ui_PropCopyKey:     string = "Copy Property Key"
    ui_PropCopyValue:   string = "Copy Decoded Property Value"
    ui_PropCopySource:  string = "Copy Source Property Value"
    ui_PropUnsupported: string = "Inspect UTF-8 Java Properties with unique keys and one record per line. The source remains available in Code."
    ui_PropByteLimit:   string = "The Java Properties outline supports files up to 1 MiB."
    ui_PropRowLimit:    string = "This Java Properties file exceeds the outline limit."
    ui_PropChanged:     string = "The Java Properties file changed. Reopen it to inspect the current source."
}

private const FrenchStringsName = "lang/fr/scope.ini.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.ini.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.ini")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
