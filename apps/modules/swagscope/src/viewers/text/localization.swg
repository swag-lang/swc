#global internal
#global namespace Viewers.PlainText

using Core, Gui

// Visible strings of the text viewer.
//
// An encoding is named by its standard spelling, so those names live in the viewer itself rather
// than in this table.
struct Texts
{
    ui_NextLogEvent:            string = "Next Log Event"
    ui_PreviousLogEvent:        string = "Previous Log Event"
    ui_NextLogError:            string = "Next Log Error"
    ui_PreviousLogError:        string = "Previous Log Error"
    ui_NextLogWarning:          string = "Next Log Warning"
    ui_PreviousLogWarning:      string = "Previous Log Warning"
    ui_LogEvents:               string = "Log Events"          // Title of the event list and tooltip of its toggle.
    ui_ShowLogEvents:           string = "Show Log Events"     // Lens command opening the event list on a severity.
    ui_GoToLogEvent:            string = "Go to Log Event"
    ui_LogAtEnd:                string = "Open Logs at the End"     // Setting starting a log on its last lines.
    ui_LogAll:                  string = "All Events"     // Severity groups of the event list.
    ui_LogErrors:               string = "Errors"
    ui_LogWarnings:             string = "Warnings"
    ui_LogInformation:          string = "Information"
    ui_LogDetails:              string = "Debug and Trace"
    ui_LogUnlabelled:           string = "No Severity"
    ui_LogTime:                 string = "Time"     // Columns of the event list.
    ui_LogSeverity:             string = "Level"
    ui_LogMessage:              string = "Message"
    ui_GoToLogTime:             string = "Go to Log Time"
    ui_LogZoomTime:             string = "Zoom to Chosen Period"     // Narrows the list and its timeline to one bar.
    ui_LogAllTimes:             string = "Show All Times"
    ui_LogPeriod:               string = "% per bar"            // Duration of one bar of the timeline.
    ui_LogUnplaced:             string = "% without a time"     // Events the timeline cannot place.
    ui_LogOthers:               string = "Other"                // Events of a bar that are neither errors nor warnings.
    ui_LogEmptyPeriod:          string = "No events"
    ui_LogNoTime:               string = "No listed event at that time."
    ui_LogDays:                 string = "% d"     // Duration in days.
    ui_LogReading:              string = "Reading log events"     // Status while events are read; a percentage may follow.
    ui_LogNoEvents:             string = "No recognized log events. The text stays searchable."
    ui_LogNoneInGroup:          string = "No event of this severity."
    ui_LogEventLimit:           string = "Only the first % events are listed."
    ui_LogEncoding:             string = "Log navigation needs UTF-8 text."
    ui_LogUnavailable:          string = "Log navigation is unavailable for this source."
    ui_LogChanged:              string = "The log changed. Reopen it to navigate the current events."
    ui_LogNoMatch:              string = "No matching log event in that direction."
    ui_FollowLog:               string = "Follow Log"
    ui_LogFollowHint:           string = "Stay at the end as new lines are appended."
    ui_LogFollowLimit:          string = "Log following needs a local UTF-8 file up to 1 MiB."
    ui_Name:                    string = "Basic Text"                                                                             // Name of this viewer in the viewer selector.
    ui_Wrap:                    string = "Wrap Long Lines"                                                                        // Option folding long lines into the view; Ctrl+Shift+W also switches it.
    ui_Numbers:                 string = "Line Numbers"                                                                           // Option numbering the lines in a gutter.
    ui_Blanks:                  string = "Show Whitespace"                                                                        // Marks spaces, tabs, and logical line breaks.
    ui_TabWidth:                string = "Tab Width"                                                                              // Option placing a tab stop every 2, 4 or 8 spaces.
    ui_Monospace:               string = "Monospace Font"                                                                         // Option preserving alignment in fixed-column text.
    ui_Encoding:                string = "Character Encoding"                                                                     // Option choosing how the bytes are read as text.
    ui_ZoomMenu:                string = "Zoom…"                                                                                  // Tooltip of the zoom value menu.
    ui_Back:                    string = "Back in Text"                                                                           // Lens command returning to the previous text destination.
    ui_Forward:                 string = "Forward in Text"                                                                        // Lens command advancing to the next text destination.
    ui_BookmarkCurrentPosition: string = "Bookmark Current Position"                                                              // Lens command naming the current line or byte position.
    ui_BookmarkNameHint:        string = "Choose a unique name for this line or position."                                        // Prompt for a bookmark name.
    ui_BookmarkDefaultName:     string = "Line %"                                                                                 // Suggested name for a bookmarked line.
    ui_BookmarkOffsetName:      string = "Byte %"                                                                                 // Suggested name when the whole-file line is unknown.
    ui_BookmarkAdd:             string = "Bookmark"                                                                               // Confirmation action when adding a bookmark.
    ui_PreviousBookmark:        string = "Previous Bookmark"                                                                      // Lens command navigating to the previous named line.
    ui_NextBookmark:            string = "Next Bookmark"                                                                          // Lens command navigating to the next named line.
    ui_ClearBookmarks:          string = "Clear Bookmarks"                                                                        // Lens command that opens a clear confirmation.
    ui_ClearBookmarksMessage:   string = "Clear all bookmarks in this text file?"                                                 // Clear confirmation prompt.
    ui_RenameBookmark:          string = "Rename Bookmark %"                                                                      // Lens action renaming a named line.
    ui_Rename:                  string = "Rename"                                                                                 // Confirmation action when renaming a bookmark.
    ui_BookmarkLine:            string = "Line %"                                                                                 // Line detail shown for a bookmark.
    ui_BookmarkOffset:          string = "Byte %"                                                                                 // Byte offset detail when its whole-file line is unknown.
    ui_BookmarkStale:           string = "File changed"                                                                           // Detail shown when bookmarks belong to an older file.
    ui_BookmarkNameInvalid:     string = "Bookmark names must be unique, nonempty, and no longer than 128 characters."            // Validation error for bookmark names.
    ui_NotText:                 string = "This file does not contain readable text. Select Hexadecimal to inspect its bytes."     // No encoding reads the file as text.
    ui_CurrentLine:             string = "line %"                                                                                 // Line under the cursor, counted in the whole file.
    ui_CurrentColumn:           string = "column %"                                                                               // Unicode character column under the cursor.
    ui_CurrentByte:             string = "byte 0x%"                                                                               // Absolute file byte offset under the cursor.
    ui_Estimated:               string = "estimated"                                                                              // Marks a lens destination inferred from sampled line lengths.
    ui_EstimatedLine:           string = "about line %"                                                                           // Estimated whole-file line near the cursor.
    ui_EstimatedOffset:         string = "near byte 0x%"                                                                          // Estimated line destination byte offset.
    ui_OneLine:                 string = "1 line"                                                                                 // Singular line count.
    ui_Lines:                   string = "% lines"                                                                                // Plural line count.
    ui_OneWord:                 string = "1 word"                                                                                 // Singular word count.
    ui_Words:                   string = "% words"                                                                                // Plural word count.
    ui_OneCharacter:            string = "1 character"                                                                            // Singular Unicode character count.
    ui_Characters:              string = "% characters"                                                                           // Plural Unicode character count.
}

private const FrenchStringsName = "lang/fr/scope.text.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.text.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the text viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Registers this viewer's string table with the application.
//
// The embedded translation is published before the table is registered, so the viewer follows
// the language of the application around it. Calling this again is a no-op.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.text")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
