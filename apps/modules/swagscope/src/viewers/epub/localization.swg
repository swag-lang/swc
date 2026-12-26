#global internal
#global namespace Viewers.Epub

using Core, Gui

// Visible strings of the EPUB reader.
struct Texts
{
    ui_Back:                 string = "Back in Book"
    ui_Forward:              string = "Forward in Book"
    ui_SetBookmark:          string = "Bookmark This Passage"
    ui_GoToBookmark:         string = "Go to Bookmark in Chapter %"
    ui_CompactColumn:        string = "Compact Reading Column"
    ui_ComfortableColumn:    string = "Comfortable Reading Column"
    ui_WideColumn:           string = "Wide Reading Column"
    ui_Flow:                 string = "Flow"
    ui_Paged:                string = "Paged"
    ui_PagedUnavailable:     string = "Paged layout is unavailable for this chapter; Flow remains active."
    err_ContentsInvalid:     string = "This book's table of contents is damaged."
    err_ContentsTooLarge:    string = "This book's table of contents is too large to display in full."
    ui_Name:                 string = "EPUB book"
    ui_Landmark:             string = "Landmark"
    ui_PrintPage:            string = "Print page %"
    ui_Previous:             string = "Previous Chapter"
    ui_Next:                 string = "Next Chapter"
    ui_Preparing:            string = "Preparing book"
    ui_CoverSubstitute:      string = "Showing the book’s declared cover image in place of its SVG cover."
    ui_CoverUndeclared:      string = "This SVG cover needs a declared cover image."
    ui_CoverMissing:         string = "The cover image declared by this book is missing."
    ui_CoverUnsupported:     string = "The declared cover image uses an unsupported format."
    ui_CoverUnreadable:      string = "The declared cover image could not be read."
    ui_CoverTooLarge:        string = "The declared cover image exceeds the preview limit."
    err_Invalid:             string = "This EPUB book has a damaged structure."
    err_TooLarge:            string = "This EPUB book is too large to open safely."
    err_UnsupportedChapter:  string = "This EPUB book has a chapter format that cannot be read."
    err_Protected:           string = "This EPUB book is encrypted, so its chapters cannot be read here."
    err_NoChapters:          string = "This EPUB book contains no readable chapters."
    ui_OneChapter:           string = "1 chapter"      // Length of a one-chapter book.
    ui_Chapters:             string = "% chapters"     // Length of a longer book.
    ui_Search:               string = "Search this book"
    ui_SearchTip:            string = "Search the whole book by default. Use chapter: text or book: text to choose a scope."
    ui_SearchIncomplete:     string = "Some chapters are too large or unreadable to search."
    ui_SearchSourceLimit:    string = "Regular expression search can read up to % from the book's chapters."
    ui_ReadAloud:            string = "Play Pre-Recorded Narration"
    ui_PauseReading:         string = "Pause Narration"
    ui_StopReading:          string = "Stop Reading"
    ui_ReadAloudTip:         string = "Play the publication's pre-recorded narration synchronized with the chapter text."
    ui_NarrationUnavailable: string = "Narration unavailable"
    err_UnsupportedAudio:    string = "This chapter's narration has no playable audio track."
    err_AudioEngine:         string = "The audio playback engine could not be started."
}

private const FrenchStringsName = "lang/fr/scope.epub.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.epub.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.epub")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
