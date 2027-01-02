#global internal
#global namespace Viewers.Captions

using Core, Gui

// Visible strings of the subtitle document viewer.
struct Texts
{
    ui_OneCue:                string = "1 cue"                         // Count of one subtitle cue.
    ui_Cues:                  string = "% cues"                        // Count of several subtitle cues.
    ui_SkippedCueRecords:     string = "Cue Records Skipped"           // Count of malformed or empty records discarded while reading the source.
    ui_OutOfOrderCues:        string = "Cues Written Out of Order"     // Cues starting before the cue written just above them in the file.
    ui_OutOfOrderCuesValue:   string = "% · first at line %"           // How many there are, and where the first one is written.
    ui_CuePosition:           string = "Cue % / %"                     // Current cue number and total, at the foot of the list.
    ui_GoToCue:               string = "Go to Cue"                     // Title of cue navigation.
    ui_GoToCueNumber:         string = "Go to Cue %"                   // Lens row going to the cue numbered after a colon.
    ui_CopyCue:               string = "Copy Cue"                      // Puts the words of the current cue on the clipboard.
    ui_CopySelectedCues:      string = "Copy Selected Cues"            // Copies the selected contiguous range with cue numbers and times.
    ui_SelectCuesHint:        string = "Select several cues"           // Tooltip of the cue sheet, over the keys that do it.
    hint_ShiftClick:          string = "click: select up to a cue"     // What a click held with Shift does.
    hint_ExtendRange:         string = "extend the selection"          // What the arrows held with Shift do.
    hint_CopyRange:           string = "copy the cues"                 // What Ctrl Shift C does.
    ui_CopyDialogue:          string = "Copy Dialogue"                 // Puts the words of every cue, without their times, on the clipboard.
    ui_CopyNormalized:        string = "Copy Normalized Transcript…"
    ui_ExportNormalized:      string = "Export Normalized Transcript…"
    ui_NormalizationTitle:    string = "Normalize Subtitle Transcript"
    ui_NormalizationLoss:     string = "The % source becomes % decoded cues in SubRip. The parser skipped % malformed or empty cue records. The normalized transcript includes only cue times and plain text. It omits source identifiers, voice annotations, styling, positioning, and markup."
    ui_NormalizationQuestion: string = "Continue with this normalized transcript?"
    ui_NormalizationFile:     string = "SubRip Subtitles"
    ui_ExportTooLarge:        string = "The normalized transcript exceeds the 64 MiB export limit."
    ui_PreviousCue:           string = "Previous Cue"                           // Command moving to the cue before the current one.
    ui_NextCue:               string = "Next Cue"                               // Command moving to the cue after the current one.
    ui_FirstCue:              string = "First Cue"                              // Command moving to the first cue.
    ui_LastCue:               string = "Last Cue"                               // Command moving to the last cue.
    ui_CueRange:              string = "Enter a cue number from 1 to %."        // Explanation above the cue input.
    ui_GoToTime:              string = "Go to Time"                             // Title and tooltip of time navigation.
    ui_TimeRange:             string = "Enter seconds, MM:SS, or HH:MM:SS."     // Explanation above the time input.
    ui_FilterDuration:        string = "Filter by Minimum Cue Duration"         // Lens action that hides shorter cues.
    ui_ClearDurationFilter:   string = "Show All Cues"                          // Restores cues hidden by the duration filter.
    ui_FilterDurationHint:    string = "Enter a minimum in seconds; enter 0 to show all cues. Search still covers every cue."
    ui_FilterMarker:          string = "Cues ≥ %{f2} s"     // Marker shown in the reading header while filtering.
    ui_OverlapMarkerHint:     string = "Colored ruler bands group overlapping cues. Click the ruler to navigate."
    ui_Name:                  string = "Subtitles"
    ui_SearchSourceLimit:     string = "Regular expression search can read up to % of cue text."

    ui_InspectCue:       string = "Inspect Cue…"
    ui_InspectCueSource: string = "Inspect Cue Source…"
    ui_CopyCueSource:    string = "Copy Source"
    ui_CueSourceLine:    string = "Source line %"
    ui_CueDetailsHeader: string = "Cue % · %–%"
    ui_CueReadingSpeed:  string = "Reading speed · %{f2} characters/s"
    ui_CueReadingCount:  string = "Unicode code points · % in %{f3} s, excluding controls."
    ui_CueIdentifier:    string = "Authored identifier"
    ui_CueSettings:      string = "Authored timing settings"
}

private const FrenchStringsName = "lang/fr/scope.subtitle.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.subtitle.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the subtitle viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Registers this viewer's string table with the application.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.subtitle")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
