#global internal
#global namespace Viewers.TomlTree

using Core, Gui

struct Texts
{
    ui_Structure:   string = "TOML Structure"
    ui_Preparing:   string = "Reading TOML"
    ui_Empty:       string = "No tables or keys."
    ui_Path:        string = "TOML Path"
    ui_CopyPath:    string = "Copy TOML Path"
    ui_CopyValue:   string = "Copy TOML Value"
    ui_Table:       string = "Table"
    ui_Text:        string = "String"
    ui_Boolean:     string = "Boolean"
    ui_Integer:     string = "Integer"
    ui_Float:       string = "Float"
    ui_DateTime:    string = "Date or time"
    ui_Array:       string = "Array"
    ui_InlineTable: string = "Inline table"
    ui_Unsupported: string = "Structure is unavailable for this TOML syntax. The source remains available in Code."
    ui_ByteLimit:   string = "TOML Structure supports files up to 1 MiB. The source remains available in Code."
    ui_EntryLimit:  string = "This file exceeds the limits of TOML Structure. The source remains available in Code."
    ui_Incomplete:  string = "Scope could not read the entire TOML file."
}

private const FrenchStringsName = "lang/fr/scope.toml.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.toml.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.toml")
}

func kindText(kind: Kind)->string
{
    switch #complete kind
    {
    case .Table:       return texts().ui_Table
    case .Text:        return texts().ui_Text
    case .Boolean:     return texts().ui_Boolean
    case .Integer:     return texts().ui_Integer
    case .Float:       return texts().ui_Float
    case .DateTime:    return texts().ui_DateTime
    case .Array:       return texts().ui_Array
    case .InlineTable: return texts().ui_InlineTable
    }
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
