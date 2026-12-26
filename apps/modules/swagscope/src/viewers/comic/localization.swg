#global internal
#global namespace Viewers.Comic

using Core, Gui

// Visible strings of the comic-book reader.
struct Texts
{
    ui_Series:      string = "Series"
    ui_Number:      string = "Number"
    ui_Volume:      string = "Volume"
    ui_Penciller:   string = "Penciller"
    ui_Name:        string = "Comic book"
    ui_Previous:    string = "Previous Page"
    ui_Next:        string = "Next Page"
    ui_First:       string = "First Page"
    ui_Last:        string = "Last Page"
    ui_RightToLeft: string = "Read Right to Left"
    ui_Preparing:   string = "Preparing page"
    ui_OnePage:     string = "1 page"      // Length of a one-page book.
    ui_Pages:       string = "% pages"     // Length of a longer book.
    err_NoPages:    string = "This comic book contains no readable pages."
}

private const FrenchStringsName = "lang/fr/scope.comic.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.comic.tweak")

private var g_Texts: Gui.TextTable!{Texts}

func texts()->*const Texts => g_Texts.values()

func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.comic")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
