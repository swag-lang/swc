#global internal
#global namespace Viewers.XmlTree

using Core, Gui

struct Texts
{
    ui_Structure:        string = "XML Structure"
    ui_Preparing:        string = "Reading XML…"
    ui_Path:             string = "XML Path"
    ui_Namespace:        string = "Namespace"
    ui_NoNamespace:      string = "None"
    ui_CopyPath:         string = "Copy XML Path"
    ui_CopyElement:      string = "Copy XML Element"
    ui_ByteLimit:        string = "The XML structure is available for files up to 1 MiB."
    ui_ElementLimit:     string = "The XML structure supports up to 8,192 elements and 64 levels."
    ui_NamespaceLimit:   string = "The XML structure supports up to 256 active namespace declarations."
    ui_InvalidNamespace: string = "The XML document has an invalid or undeclared namespace prefix."
    ui_Invalid:          string = "The structure could not be read as UTF-8 XML."
    ui_DocumentType:     string = "Document type declarations and external resources are unavailable in the XML structure."
    ui_Incomplete:       string = "Scope could not read the entire XML file."
}

private const FrenchStringsName = "lang/fr/scope.xml.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.xml.tweak")

private var g_Texts: Texts

func texts()->*const Texts => ref g_Texts

func registerTexts(app: *Application)
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.xml")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
