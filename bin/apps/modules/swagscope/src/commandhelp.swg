using Core

// What each command of Swag Scope is for, in the language of the application.
//
// The lens shows it under the command line of a command, and MCP lists it as the description of
// the command. [[Gui.Lens.View.addHelp]] registers this function with the lens; a test of the
// application checks that every command of its window has one.
func commandHelp(id: string)->string
{
    switch id
    {
    case "scope.open": return appStrings().help_Open
    case "scope.explore": return appStrings().help_Explore
    case "scope.print": return appStrings().help_Print
    case "scope.close": return appStrings().help_Close
    case "scope.fullScreen": return appStrings().help_FullScreen
    case "scope.generalOptions": return appStrings().help_GeneralOptions
    case "scope.viewer.choose": return appStrings().help_ViewerChoose
    case "scope.text.setZoom": return appStrings().help_TextSetZoom
    case "scope.text.bookmark.goTo": return appStrings().help_TextBookmarkGoTo
    case "scope.text.history.back": return appStrings().help_TextHistoryBack
    case "scope.text.history.forward": return appStrings().help_TextHistoryForward
    case "scope.text.bookmark.add": return appStrings().help_TextBookmarkAdd
    case "scope.text.bookmark.previous": return appStrings().help_TextBookmarkPrevious
    case "scope.text.bookmark.next": return appStrings().help_TextBookmarkNext
    case "scope.text.bookmark.clear": return appStrings().help_TextBookmarkClear
    case "scope.text.bookmark.rename": return appStrings().help_TextBookmarkRename
    case "scope.text.wrap": return appStrings().help_TextWrap
    case "scope.text.numbers": return appStrings().help_TextNumbers
    case "scope.text.blanks": return appStrings().help_TextBlanks
    case "scope.text.tabWidth.2": return appStrings().help_TextTabWidth2
    case "scope.text.tabWidth.4": return appStrings().help_TextTabWidth4
    case "scope.text.tabWidth.8": return appStrings().help_TextTabWidth8
    case "scope.text.monospace": return appStrings().help_TextMonospace
    case "scope.viewer.zoomIn": return appStrings().help_ViewerZoomIn
    case "scope.viewer.zoomOut": return appStrings().help_ViewerZoomOut
    case "scope.viewer.zoomReset": return appStrings().help_ViewerZoomReset
    case "scope.text.zoomMenu": return appStrings().help_TextZoomMenu
    case "scope.text.options": return appStrings().help_TextOptions
    case "scope.file.openSibling": return appStrings().help_FileOpenSibling
    case "scope.viewer.revealOffset": return appStrings().help_ViewerRevealOffset
    case "scope.reload": return appStrings().help_Reload
    case "scope.previousFile": return appStrings().help_PreviousFile
    case "scope.nextFile": return appStrings().help_NextFile
    case "scope.information.computeSha256": return appStrings().help_InformationComputeSha256
    case "scope.file.openDefault": return appStrings().help_FileOpenDefault
    case "scope.file.openWith": return appStrings().help_FileOpenWith
    case "scope.file.locate": return appStrings().help_FileLocate
    case "scope.file.copyPath": return appStrings().help_FileCopyPath
    case "scope.file.copyName": return appStrings().help_FileCopyName
    case "scope.file.forget": return appStrings().help_FileForget
    case "scope.file.openLink": return appStrings().help_FileOpenLink
    case "scope.sameKind": return appStrings().help_SameKind
    case "scope.file.copyFacts": return appStrings().help_FileCopyFacts
    case "scope.clearHistory": return appStrings().help_ClearHistory
    case "scope.explore.openPlace": return appStrings().help_ExploreOpenPlace
    case "scope.places": return appStrings().help_Places
    case "scope.explore.onlineMovies": return appStrings().help_ExploreOnlineMovies
    case "scope.explore.onlineMusic": return appStrings().help_ExploreOnlineMusic
    case "scope.goToLine": return appStrings().help_GoToLine
    case "scope.find": return appStrings().help_Find
    case "scope.findNext": return appStrings().help_FindNext
    case "scope.findPrevious": return appStrings().help_FindPrevious
    case "scope.search.match": return appStrings().help_SearchMatch
    case "scope.search.matchCase": return appStrings().help_SearchMatchCase
    case "scope.search.wholeWord": return appStrings().help_SearchWholeWord
    case "scope.search.regularExpression": return appStrings().help_SearchRegularExpression
    case "scope.information": return appStrings().help_Information
    case "scope.play.once": return appStrings().help_PlayOnce
    case "scope.play.repeat": return appStrings().help_PlayRepeat
    case "scope.play.folder": return appStrings().help_PlayFolder
    case "scope.play.shuffle": return appStrings().help_PlayShuffle
    case "scope.about": return appStrings().help_About
    case "scope.quit": return appStrings().help_Quit
    }

    if Utf8.startsWith(id, "scope.text.encoding.encoding.")
    {
        return appStrings().help_Encoding
    }

    return ""
}
