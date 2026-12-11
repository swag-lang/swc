#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui

// Completed, malformed and oversized expressions stay distinguishable in the real search field.
// Whole-word and case choices still apply to names, and a zero-width expression shows no row.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false)
    let explorer = unwrap window.explorer
    for name in ["élan.txt", "Élan.md", "élancée.txt", "élancée-élan.txt", "notes.txt"]
    {
        explorer.entries.add({name: name, attempted: true})
    }

    showBoard(ref host, window, "Documents", "Notes")
    window.sendCommandEvent(ViewerCommands.Find)
    window.sendCommandEvent(ViewerCommands.RegularExpression)
    window.searchBox.setText("élan")
    Swag.require(explorer.shown.count == 4)
    window.sendCommandEvent(ViewerCommands.WholeWord)
    Swag.require(explorer.shown.count == 3)
    window.sendCommandEvent(ViewerCommands.MatchCase)
    Swag.require(explorer.shown.count == 2)
    window.searchBox.setText(#raw "^élan\.txt$")
    Swag.require(explorer.shown.count == 1 and explorer.entries[explorer.shown[0]].name == "élan.txt")

    let texts = appStrings()
    window.searchBox.setText("^")
    Swag.require(window.searchBox.isValid() and explorer.shown.isEmpty())
    Swag.require(explorer.emptyListingMessage() == texts.explore_NoMatches)

    window.searchBox.setText("(")
    Swag.require(not window.searchBox.isValid() and explorer.shown.isEmpty())
    Swag.require(explorer.footLabel.text() == texts.ui_SearchInvalidRegularExpression)

    var oversized: String
    for 513
    {
        oversized += "a"
    }

    window.searchBox.setText(oversized)
    Swag.require(window.searchBox.isValid() and explorer.shown.isEmpty())
    Swag.require(explorer.footLabel.text() == texts.ui_SearchRegexPatternLimit)
    Swag.require(window.searchBox.toolTip == texts.ui_SearchRegexPatternLimit)

    window.sendCommandEvent(ViewerCommands.RegularExpression)
    Swag.require(explorer.emptyListingMessage() == texts.explore_NoMatches)
    window.searchBox.setText("")
    Swag.require(explorer.shown.count == 5 and window.searchBox.toolTip == texts.ui_FilterFiles)
}

// Individually short filenames must share the same budget. An early match cannot make an
// incomplete listing look complete, and a cheaper expression can recover the same occurrence.
#test
{
    var host: Testing.HeadlessHost
    let window   = boardWindow(ref host, false, films: false)
    let explorer = unwrap window.explorer
    explorer.entries.add({name: "needle.txt", attempted: true})
    var prefix: String
    for 32
    {
        prefix += "quiet-"
    }

    for index in 1_024
    {
        explorer.entries.add({name: Format.toString("%-%.txt", prefix, index), attempted: true})
    }

    showBoard(ref host, window, "Documents", "Notes")
    window.sendCommandEvent(ViewerCommands.Find)
    window.sendCommandEvent(ViewerCommands.RegularExpression)
    window.searchBox.setText("needle")
    let texts = appStrings()
    Swag.require(window.searchBox.isValid() and explorer.shown.isEmpty())
    Swag.require(explorer.footLabel.text() == texts.ui_SearchRegexWorkLimit)
    Swag.require(explorer.emptyListingMessage() == texts.ui_SearchRegexWorkLimit)
    Swag.require(window.searchBox.toolTip == texts.ui_SearchRegexWorkLimit)

    window.searchBox.setText(#raw "^needle\.txt$")
    Swag.require(explorer.shown.count == 1 and explorer.shown[0] == 0)
    Swag.require(window.searchBox.toolTip == texts.ui_FilterFiles)
}
