#global internal
#global namespace Viewers.Pptx

using Core, Gui

struct Texts
{
    ui_ReadNotes:        string = "Read Speaker Notes"
    ui_NotesMode:        string = "speaker notes"
    ui_NoNotes:          string = "This slide has no speaker notes."
    ui_Previous:         string = "Previous Slide"
    ui_Next:             string = "Next Slide"
    ui_First:            string = "First Slide"
    ui_Last:             string = "Last Slide"
    ui_ShowSlides:       string = "Show Slides"
    ui_SlideShow:        string = "Slide Show"
    ui_LeaveSlideShow:   string = "Leave Slide Show"
    ui_ReadText:         string = "Read Slide Text"
    ui_TextMode:         string = "text view"
    ui_Simplified:       string = "simplified layout"
    ui_Name:             string = "Presentation"
    ui_Drawing:          string = "OpenDocument Drawing"
    ui_Preparing:        string = "Preparing presentation"
    ui_PreparingDrawing: string = "Preparing drawing"
    ui_Details:          string = "Presentation · % slides · % images not shown"
    ui_Slide:            string = "Slide %"
    ui_Page:             string = "Page %"
    ui_Pages:            string = "Pages"
    ui_PreviousPage:     string = "Previous Page"
    ui_NextPage:         string = "Next Page"
    ui_FirstPage:        string = "First Page"
    ui_LastPage:         string = "Last Page"
    ui_ShowPages:        string = "Show Pages"
    ui_ReadPageText:     string = "Read Page Text"
    ui_Titles:           string = "Titles"
    ui_ShowThumbnails:   string = "Show Slide Thumbnails"
    ui_Thumbnails:       string = "Slides"
    ui_ImageOmitted:     string = "[Image not shown]"
    ui_ChartOmitted:     string = "Chart not shown"
    ui_DiagramOmitted:   string = "Diagram not shown"
    ui_TableOmitted:     string = "Table not shown"
    ui_FrameOmitted:     string = "Embedded object not shown"
    ui_OmitsPictures:    string = "pictures"
    ui_OmitsCharts:      string = "charts"
    ui_OmitsDiagrams:    string = "diagrams"
    ui_OmitsObjects:     string = "embedded objects"
    ui_OmitsTables:      string = "tables"
    ui_OmitsOutlines:    string = "shape outlines"
    ui_OmitsPaint:       string = "fills or lines"
    ui_OmitsText:        string = "text layout"
    ui_OmitsPlacement:   string = "object positions"
    ui_OmitsBackground:  string = "background"
    ui_ImageDescription: string = "Embedded image"
    ui_SearchIncomplete: string = "Part of this file could not be read and was not searched."
    err_Invalid:         string = "This presentation has a damaged structure."
    err_TooLarge:        string = "This presentation is too large to open safely."
    err_Changed:         string = "This presentation changed. Reopen it to read this slide."
    err_LegacyFormat:    string = "Legacy PowerPoint .ppt and .pps files are not supported; open a .pptx, .ppsx, or .pptm file."
    err_TemplateFormat:  string = "PowerPoint template files are not supported."
}

private const FrenchStringsName = "lang/fr/scope.pptx.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.pptx.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.pptx")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
