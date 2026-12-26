#global internal
#global namespace Viewers.Sound

using Core, Gui

// Visible strings of the sound viewer.
//
// Units keep their symbol in every language — `Hz`, `ms`, `s` and `bit` are read the same way
// everywhere — so only the words around them are translated.
struct Texts
{
    ui_TipPlay:            string = "Play"                   // Tooltip of the transport button while stopped or paused.
    ui_TipPause:           string = "Pause"                  // Tooltip of the transport button while playing.
    ui_TipStop:            string = "Stop"                   // Tooltip of the stop button.
    ui_TipBackward:        string = "Back 10 Seconds"        // Tooltip of the backward seek button.
    ui_TipForward:         string = "Forward 10 Seconds"     // Tooltip of the forward seek button.
    ui_TipSeek:            string = "Seek"                   // Tooltip of the playback timeline.
    cmd_VolumeUp:          string = "Increase Volume"        // Raises volume by one step.
    cmd_VolumeDown:        string = "Decrease Volume"        // Lowers volume by one step.
    cmd_GoToBeginning:     string = "Go to Beginning"        // Seeks to the start of the recording.
    cmd_GoToTime:          string = "Go to Time…"            // Lens command opening the numeric time prompt.
    ui_Go:                 string = "Go"                     // Primary action accepting a valid time.
    ui_TimeHelp:           string = "Enter mm:ss or hh:mm:ss, or +30 / -10 seconds."
    ui_TimeError:          string = "Enter a time within this recording: mm:ss, hh:mm:ss, or a signed number of seconds."
    cmd_GoToSampleFrame:   string = "Go to Sample Frame…"
    ui_SampleFrameHelp:    string = "Enter a decoded sample frame from 0 to % at % Hz. Each frame contains one sample per channel."
    cmd_Faster:            string = "Play Faster"                      // Lens command moving playback one rate up; the pitch rises with it.
    cmd_Slower:            string = "Play Slower"                      // Lens command moving playback one rate down.
    cmd_LoopStart:         string = "Start Loop Here"                  // Lens command marking where the looped passage starts.
    cmd_LoopEnd:           string = "End Loop Here"                    // Lens command marking where it ends, playback then repeating it.
    cmd_LoopClear:         string = "Stop Looping"                     // Lens command removing the looped passage.
    ui_Loop:               string = "loop %–%"                         // Looped passage in the summary: its start and end times.
    cmd_AddMarker:         string = "Add Session Marker"               // Adds a temporary marker at the current position.
    cmd_GoToLandmark:      string = "Go to Marker"                     // Command that takes the number of a marker.
    cmd_PreviousLandmark:  string = "Previous Marker"                  // Seeks to the previous marker.
    cmd_NextLandmark:      string = "Next Marker"                      // Seeks to the next marker.
    cmd_NavigationBack:    string = "Back in Listening History"        // Returns to a recent seek position.
    cmd_NavigationForward: string = "Forward in Listening History"     // Replays a position left by Back.
    ui_Landmarks:          string = "% markers"                        // Summary count of available markers.
    ui_OneLandmark:        string = "1 marker"                         // The same summary for one marker.
    ui_DamagedMarkers:     string = "damaged markers ignored"          // The file holds markers that cannot be read.
    ui_OmittedMarkers:     string = "some markers left out"            // Markers or loops outside the sound, or too many of them.
    cmd_ReadMarkers:       string = "Read Markers and Loops"           // Typed command returning the marks of the sound to a caller.
    cmd_PlayLoop:          string = "Play Loop"                        // Repeats a loop of the file.
    ui_LoopRow:            string = "Loop % · %{f3}–%{f3} s"           // One loop in the lens: its number, start and end.
    ui_LoopAlternating:    string = "alternating, played forward"      // The file asks for a loop that goes back and forth.
    ui_LoopBackward:       string = "backward, played forward"         // The file asks for a loop that plays backward.
    ui_LoopCustom:         string = "special, played forward"          // The file asks for a loop only its sampler knows.
    ui_Loops:              string = "Loops (Frames)"                   // Section of the information sheet.
    ui_LoopNumber:         string = "Loop %"
    ui_LoopsOmitted:       string = "Loops omitted · %"
    ui_InvalidCues:        string = "invalid cue timing ignored"     // Warns that at least one sidecar cue was rejected.
    ui_Sidecar:            string = "sidecar"                        // Origin of a marker read from a .cue file.
    ui_Session:            string = "session"                        // Origin of a temporary marker made while listening.
    ui_Embedded:           string = "embedded"                       // Origin of a marker stored in the media.
    word_Track:            string = "Track %"                        // Default label for an unnamed CUE track.
    word_Marker:           string = "Marker %"                       // Label for a temporary session marker.
    ui_NoEngine:           string = "Playback unavailable"           // Tooltip when no audio engine could be acquired.
    ui_PictureUnavailable: string = "Picture unavailable (%)"        // Sound remains playable with the named picture codec unavailable.
    cmd_SeparateWaveforms: string = "Show Separate Waveforms"
    cmd_CombineWaveform:   string = "Show Combined Waveform"
    ui_LeftChannel:        string = "Left"
    ui_RightChannel:       string = "Right"
    ui_NumberedChannel:    string = "Channel %"
    word_Channel:          string = "channel"      // One audio channel.
    word_Channels:         string = "channels"     // Several audio channels.

    cmd_InspectWaveformRange:  string = "Inspect Waveform Range…"
    cmd_ShowFullWaveform:      string = "Show Full Waveform"
    ui_ShowWaveformRange:      string = "Show Range"
    ui_WaveformRangeStart:     string = "Start"
    ui_WaveformRangeEnd:       string = "End"
    ui_WaveformRangeStartHelp: string = "Enter seconds, mm:ss, or hh:mm:ss."
    ui_WaveformRangeEndHelp:   string = "The end must be after the start and within the recording."
    ui_WaveformRangeSpan:      string = "Span %"
    ui_WaveformDetailSpan:     string = "Span % · % sample frames"

    // Sample rate, channel count and sample width supplement the clock in the transport.
    ui_Details: string = "% Hz · % · % bit"
    ui_Name:    string = "Sound"

    ui_BroadcastWave:                string = "Broadcast Wave"
    ui_BroadcastDescription:         string = "Description"
    ui_BroadcastOriginator:          string = "Originator"
    ui_BroadcastOriginatorReference: string = "Originator Reference"
    ui_BroadcastDate:                string = "Origination Date"
    ui_BroadcastTime:                string = "Origination Time"
    ui_BroadcastTimeReference:       string = "Time Reference (Frames)"
    ui_BroadcastVersion:             string = "BWF Version"

    ui_OggSourceComments:   string = "Ogg Source Comments"
    ui_OggCommentsOmitted:  string = "Ogg comments omitted · %"
    ui_FlacSourceComments:  string = "FLAC Source Comments"
    ui_FlacCommentsOmitted: string = "FLAC comments omitted · %"
}

private const FrenchStringsName = "lang/fr/scope.sound.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.sound.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the sound viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Returns `count` followed by the noun in the form that count calls for.
func channelCountText(count: u32)->String => Format.toString("% %", count, count == 1 ? texts().word_Channel : texts().word_Channels)

// Registers this viewer's string table with the application.
//
// The embedded translation is published before the table is registered, so the viewer follows
// the language of the application around it. Calling this again is a no-op.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.sound")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
