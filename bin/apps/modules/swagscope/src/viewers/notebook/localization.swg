#global internal
#global namespace Viewers.Notebook

using Core, Gui

struct Texts
{
    ui_OneCell:           string = "1 cell"
    ui_Cells:             string = "% cells"
    ui_Search:            string = "Search cells and outputs"
    ui_SearchTip:         string = "Search visible cell source and plain-text outputs. Prefix with source: or output: to choose one."
    ui_Name:              string = "Notebook"
    ui_MarkdownCell:      string = "Markdown cell %"
    ui_InlineRun:         string = "Run"
    ui_InlineStop:        string = "Stop"
    ui_InlineRestart:     string = "Restart"
    ui_CodeCell:          string = "Code cell %"
    ui_In:                string = "In [%]"
    ui_Output:            string = "Output"
    ui_SavedRaster:       string = "Saved image"
    ui_AttachmentOmitted: string = "Notebook attachment unavailable"
    ui_Error:             string = "Error"
    ui_RichOmitted:       string = "Rich output omitted"
    ui_RichOmittedDetail: string = "Open the notebook source to inspect unavailable MIME representations."
    ui_RawCell:           string = "% cell % · source"
    ui_Metadata:          string = "Notebook metadata"
    ui_Kernel:            string = "Kernel"
    ui_KernelId:          string = "Kernel identifier"
    ui_KernelLanguage:    string = "Kernel language"
    ui_Language:          string = "Language"
    ui_LanguageVersion:   string = "Language version"
    ui_InfoFailed:        string = "Could not read notebook file information"
    ui_TooLarge:          string = "Notebook is too large to open"
    ui_ReadFailed:        string = "Could not read notebook source"
    ui_Invalid:           string = "Notebook JSON is invalid or uses an unsupported source shape"
}

private const FrenchStringsName = "lang/fr/scope.notebook.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.notebook.tweak")
private var g_Texts: Texts

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}

func texts()->*const Texts => ref g_Texts

func registerTexts(app: *Application)
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.notebook")
}
