#global internal
#global namespace Viewers.Rtf

using Core, Gui

// Visible strings of the Rich Text Format reader.
struct Texts
{
    ui_Name:                    string = "Rich text document"
    ui_Preparing:               string = "Preparing document"
    ui_Details:                 string = "Rich text document · % paragraphs"
    ui_StylesSimplified:        string = " · some styles simplified"
    ui_UnsupportedFontCodePage: string = " · unsupported font code page %"
    ui_ColumnsSimplified:       string = " · text columns shown as one"
    ui_OneTable:                string = " · 1 table"
    ui_Tables:                  string = " · % tables"
    ui_OneNote:                 string = " · 1 note"
    ui_Notes:                   string = " · % notes"
    ui_OneComment:              string = " · 1 comment"
    ui_Comments:                string = " · % comments"
    ui_CommentsTitle:           string = "Comments"
    ui_Revisions:               string = " · tracked changes shown"
    ui_OneImage:                string = " · 1 image"
    ui_OneOmitted:              string = " · 1 image or object not shown"
    ui_Images:                  string = " · % images"
    ui_Omitted:                 string = " · % images or objects not shown"
    ui_ImageDescription:        string = "Embedded image"
    ui_ImageOmitted:            string = "[Image not shown]"
    ui_ObjectOmitted:           string = "[Embedded object not shown]"
    err_Invalid:                string = "This rich text document has a damaged structure."
    err_TooLarge:               string = "This rich text document is too large to open safely."
}

private const FrenchStringsName = "lang/fr/scope.rtf.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.rtf.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.rtf")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
