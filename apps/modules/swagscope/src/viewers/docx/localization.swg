#global internal
#global namespace Viewers.Docx

using Core, Gui

// Visible strings of the Word document reader.
struct Texts
{
    ui_Name:                    string = "Word document"
    ui_Preparing:               string = "Preparing document"
    ui_Details:                 string = "Word document · % paragraphs"
    ui_OneParagraph:            string = "Word document · 1 paragraph"
    ui_OneTable:                string = " · 1 table"
    ui_Tables:                  string = " · % tables"
    ui_OneImageOmitted:         string = " · 1 image not shown"
    ui_ImagesOmitted:           string = " · % images not shown"
    ui_StylesSimplified:        string = " · some styles simplified"
    ui_TableMergesSimplified:   string = " · some table cell merges simplified"
    ui_PageElementsSimplified:  string = " · headers and footers simplified"
    ui_SectionLayoutSimplified: string = " · some section layouts simplified"
    ui_FootnotesTitle:          string = "Footnotes"
    ui_FootnoteOmitted:         string = "[Footnote not shown]"
    ui_FootnoteReturn:          string = "Return to reference %"
    ui_FootnotesSimplified:     string = " · footnote placement or formatting simplified"
    ui_EndnotesTitle:           string = "Endnotes"
    ui_EndnoteOmitted:          string = "[Endnote not shown]"
    ui_EndnoteReturn:           string = "Return to reference %"
    ui_EndnotesSimplified:      string = " · endnote placement or formatting simplified"
    ui_CommentsTitle:           string = "Comments"
    ui_CommentOmitted:          string = "[Comment not shown]"
    ui_CommentReturn:           string = "Return to comment range"
    ui_CommentResolved:         string = "Resolved"
    ui_CommentsSimplified:      string = " · some comments simplified"
    ui_LinksSimplified:         string = " · some links simplified"
    ui_LinkOmitted:             string = "[Link not followed]"
    ui_FieldNoResult:           string = "[Field result not saved]"
    ui_FieldsSimplified:        string = " · some fields have no saved result"
    ui_EquationsSimplified:     string = " · some equations simplified"
    ui_ChangesTitle:            string = "Tracked changes"
    ui_ChangeInserted:          string = "Inserted"
    ui_ChangeDeleted:           string = "Deleted"
    ui_ChangeMovedFrom:         string = "Moved from here"
    ui_ChangeMovedTo:           string = "Moved here"
    ui_ChangeParagraphInserted: string = "Paragraph mark inserted"
    ui_ChangeParagraphDeleted:  string = "Paragraph mark deleted"
    ui_ChangeRowInserted:       string = "Table row inserted"
    ui_ChangeRowDeleted:        string = "Table row deleted"
    ui_ChangeRunFormat:         string = "Character formatting changed"
    ui_ChangeParagraphFormat:   string = "Paragraph formatting changed"
    ui_ChangeTableFormat:       string = "Table formatting changed"
    ui_ChangeSectionFormat:     string = "Section formatting changed"
    ui_ChangeInParagraph:       string = "paragraph %"
    ui_ChangeInTable:           string = "table paragraph %"
    ui_ChangeToParagraph:       string = " to %"
    ui_OneChange:               string = " · 1 tracked change"
    ui_Changes:                 string = " · % tracked changes"
    ui_NoChanges:               string = "This document has no tracked changes."
    cmd_ShowMarkup:             string = "Show Tracked Changes"
    cmd_NextChange:             string = "Next Tracked Change"
    cmd_PreviousChange:         string = "Previous Tracked Change"
    cmd_GoToChange:             string = "Go to Tracked Change"
    ui_ImageOmitted:            string = "[Image not shown]"
    err_Invalid:                string = "This Word document has a damaged structure."
    err_TooLarge:               string = "This Word document is too large to open safely."
}

private const FrenchStringsName = "lang/fr/scope.docx.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.docx.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.docx")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
