#global internal
#global namespace Viewers.Trace

using Core, Gui

struct Texts
{
    ui_Name:                string = "Performance Trace"
    ui_NativeFormat:        string = "Perfetto · Protobuf"
    ui_JsonFormat:          string = "Trace Event · JSON"
    ui_GzipFormat:          string = "Trace Event · Compressed JSON"
    ui_Fit:                 string = "Entire Trace"
    ui_QueueId:             string = "Queue %"
    ui_TrackId:             string = "TID %"
    ui_Overview:            string = "Overview"
    ui_Elapsed:             string = "Elapsed Time"
    ui_TrackCount:          string = "% tracks"
    ui_VisibleTracks:       string = "% of % tracks"
    ui_Tracks:              string = "Tracks"
    ui_Track:               string = "Track %"
    ui_Process:             string = "Process %"
    ui_Total:               string = "% · % tracks · % events"
    ui_TotalFrames:         string = "% · % tracks · % frames · % events"
    ui_NoEvents:            string = "This trace contains no displayable events."
    ui_FrameEvent:          string = "Frame Event"
    ui_Selection:           string = "Selected Event"
    ui_Unnamed:             string = "Unnamed Event"
    ui_Start:               string = "Start in trace"
    ui_End:                 string = "End in trace"
    ui_Duration:            string = "Total duration"
    ui_Self:                string = "Self time"
    ui_Frame:               string = "Related frame"
    ui_Value:               string = "Value"
    ui_Children:            string = "Nested Events"
    ui_Arguments:           string = "Event Details"
    ui_AssetType:           string = "Asset type"
    ui_BytesRead:           string = "Bytes read"
    ui_Find:                string = "Search Events"
    cmd_Fit:                string = "Fit Entire Trace"
    cmd_ZoomIn:             string = "Zoom In"
    cmd_ZoomOut:            string = "Zoom Out"
    cmd_Frame:              string = "Frame Selected Event"
    cmd_Select:             string = "Select Trace Event"
    cmd_Clear:              string = "Close Event Details"
    cmd_Inspect:            string = "Read Trace View"
    cmd_Range:              string = "Show Time Range"
    cmd_Measure:            string = "Measure Time Range"
    cmd_ClearMeasurement:   string = "Clear Measurement"
    cmd_HideTracks:         string = "Hide Selected Tracks"
    cmd_ShowTracks:         string = "Show All Tracks"
    cmd_ExpandTracks:       string = "Expand Selected Tracks"
    cmd_CollapseTracks:     string = "Collapse Selected Tracks"
    cmd_ExpandAllTracks:    string = "Expand All Tracks"
    cmd_CollapseAllTracks:  string = "Collapse All Tracks"
    desc_HideTracks:        string = "Remove the selected tracks from the timeline."
    desc_ShowTracks:        string = "Restore every hidden track."
    desc_ExpandTracks:      string = "Show nested event rows in the selected tracks."
    desc_CollapseTracks:    string = "Give the selected tracks one row each."
    desc_ExpandAllTracks:   string = "Show nested event rows in all visible tracks."
    desc_CollapseAllTracks: string = "Give every visible track one row."
    desc_Fit:               string = "Show the complete time range."
    desc_ZoomIn:            string = "Magnify the center of the visible time range."
    desc_ZoomOut:           string = "Show more time around the center of the view."
    desc_Frame:             string = "Center the time range on the current event."
    desc_Select:            string = "Inspect the event at a track and event index."
    desc_Clear:             string = "Clear the selected event and free its space."
    desc_Inspect:           string = "Read the visible time range, measurement, track count, and selected event."
    desc_Range:             string = "Show an interval measured from the beginning of the trace."
    desc_Measure:           string = "Display how much time elapsed between two points on the ruler."
    desc_ClearMeasurement:  string = "Remove the measured interval from the timeline."
    args_Select:            string = "--track <zero-based track index> --event <zero-based event index> [--reveal=true|false]"
    args_Range:             string = "--start-us <elapsed microseconds> --end-us <elapsed microseconds>"
    ui_Analyze:                   string = "Analyze"
    ui_AnalysisEvent:             string = "Event"
    ui_AnalysisTrack:             string = "Track"
    ui_AnalysisCount:             string = "Occurrences"
    ui_AnalysisInclusive:         string = "Inclusive"
    ui_AnalysisSelf:              string = "Self"
    ui_AnalysisNeedsRange:        string = "Drag the elapsed-time ruler to measure a range."
    ui_AnalysisPending:           string = "Analyzing…"
    ui_AnalysisFailed:            string = "Could not analyze this range."
    ui_AnalysisVisibleTracks:     string = "Visible tracks"
    ui_AnalysisSelectedTracks:    string = "Selected tracks"
    ui_AnalysisSummary:           string = "Elapsed % · % · % (%)"
    ui_AnalysisTotals:            string = "Summed spans % inclusive, % self · % events"
    cmd_Analyze:                  string = "Analyze Measured Range"
    cmd_CloseAnalysis:            string = "Close Range Analysis"
    cmd_InspectAnalysis:          string = "Read Range Analysis"
    cmd_SortAnalysis:             string = "Sort Range Analysis"
    desc_Analyze:                 string = "Count events and sum their time in the measured range on the selected or visible tracks."
    desc_CloseAnalysis:           string = "Close the analysis of the measured range."
    desc_InspectAnalysis:         string = "Read the interval, included tracks, and totals by event and track."
    desc_SortAnalysis:            string = "Order the measured range results by a column."
    args_AnalysisSort:            string = "--column <0 event, 1 track, 2 occurrences, 3 inclusive, 4 self> [--descending=true|false]"
    err_AnalysisSort:             string = "The sort column must be between 0 and 4."
    err_Range:              string = "The start and end must define a positive range within the trace."
    err_Invalid:            string = "Swag Scope could not read this performance trace."
    err_TooLarge:           string = "This trace exceeds the viewer’s resource limit."
    err_TooManyEvents:      string = "This trace contains more than five million events."
    err_NeedPerfetto:       string = "Opening native Perfetto traces requires trace_processor_shell on PATH."
}

private const FrenchName = "lang/fr/scope.trace.tweak"
private const FrenchText = #include("../../../datas/lang/fr/scope.trace.tweak")
private var g_Texts: Texts

func texts()->*const Texts => ref g_Texts

func registerTexts(app: *Application)
{
    app.resources.addEmbedded(FrenchName, FrenchText)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.trace")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchText), requireComplete: true)
}
