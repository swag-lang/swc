#global internal
#global namespace Viewers.Midi

using Core, Gui

// Visible strings of the MIDI viewer.
struct Texts
{
    ui_Track:                string = "Track"     // Option choosing which track the roll shows.
    ui_AllTracks:            string = "All Tracks"
    ui_TrackName:            string = "Track %"
    ui_NoteDetails:          string = "% · Onset % ticks · Duration % ticks · Velocity %"
    ui_ZoomOut:              string = "Zoom Out"
    ui_ZoomIn:               string = "Zoom In"
    cmd_ZoomPitchIn:         string = "Zoom In Vertically"
    cmd_ZoomPitchOut:        string = "Zoom Out Vertically"
    ui_Fit:                  string = "Fit Complete Score"
    ui_ZoomMenu:             string = "Zoom…"
    ui_PitchLabels:          string = "Pitch Labels"
    ui_PitchReference:       string = "C4 = MIDI 60"
    ui_PitchScientific:      string = "C4 Names"
    ui_PitchMidiNumber:      string = "MIDI Numbers"
    ui_KeyboardWidth:        string = "Piano Keyboard Width"
    ui_KeyboardCompact:      string = "Compact"
    ui_KeyboardStandard:     string = "Standard"
    ui_KeyboardWide:         string = "Wide"
    ui_ScaleHighlight:       string = "Scale Highlight"
    ui_ScaleHighlightDetail: string = "In Piano Roll, colors scale pitches; the keyboard follows the first visible time."
    ui_Off:                  string = "Off"
    ui_On:                   string = "On"
    ui_PianoRoll:            string = "PIANO ROLL"
    cmd_ShowTempoMarks:      string = "Show Tempo Marks"
    cmd_HideTempoMarks:      string = "Hide Tempo Marks"
    cmd_PreviousTempoMark:   string = "Previous Tempo Mark"
    cmd_NextTempoMark:       string = "Next Tempo Mark"
    ui_Tempo:                string = "Tempo"
    ui_TempoMark:            string = "%{f3} BPM · Tick %"
    ui_TimedTempoMark:       string = "%{f3} BPM · Tick % · %{f6} s"
    ui_NoNotes:              string = "No note events"
    ui_OneTrack:             string = "1 track"
    ui_Tracks:               string = "% tracks"
    ui_OneNote:              string = "1 note"
    ui_Notes:                string = "% notes"
    ui_Summary:              string = "% · % · % · % BPM · % · %"
    ui_Details:              string = "% · % · % · %"     // Tracks, meter, notes and length, at the foot of the score.
    ui_Channel:              string = "channel %"         // The channel a track plays on, under its name.
    ui_Percussion:           string = "percussion"        // What the tenth channel plays, in the information sheet.
    ui_Presentation:         string = "Presentation"      // Option choosing how the score is laid out.
    ui_Muted:                string = "muted"             // Stands under the name of a track that is not heard.
    ui_Solo:                 string = "solo"              // Stands under the name of a track heard alone.
    ui_MutedTracks:          string = "Muted Tracks"      // Option opening the tracks that can be silenced.
    ui_SoloedTracks:         string = "Soloed Tracks"     // Option opening the tracks that can be heard alone.
    ui_None:                 string = "None"              // No track is muted or soloed.
    ui_BeatsPerMinute:       string = "% BPM"             // Tempo at the play head.
    ui_SilentPlayback:       string = "Pause (no audio output, the score plays silently)"
    ui_NotPlayable:          string = "This score cannot be played"
    ui_TimeError:            string = "Enter a time within this score: mm:ss, hh:mm:ss, or a signed number of seconds."
    cmd_MuteTrack:           string = "Mute Track"     // Silences one track, or lets it be heard again.
    cmd_SoloTrack:           string = "Solo Track"     // Lets one track be heard alone, or with the others again.
    cmd_HearAllTracks:       string = "Hear All Tracks"
    cmd_FollowPlayback:      string = "Follow Playback"     // Turns the page of the roll with the play head.
    ui_ByTrack:              string = "Tracks"              // One lane per track.
    ui_ByPitch:              string = "Piano Roll"          // One row per key.
    ui_OneChange:            string = "1 change"            // A tempo, meter or key that changes once in the file.
    ui_Changes:              string = "% changes"           // A tempo, meter or key that changes several times.
    ui_Major:                string = "major"
    ui_Minor:                string = "minor"
    ui_UnmatchedNoteOffs:    string = "Unmatched note-offs"     // Releases of a key that was not sounding.
    ui_RetriggeredNotes:     string = "Retriggered notes"       // Notes cut by a new press of their key.
    ui_UnreleasedNotes:      string = "Unreleased notes"        // Notes the end of their track cuts.
    err_TooLarge:            string = "the MIDI viewer accepts files up to 32 MiB"
    err_TooManyNotes:        string = "the MIDI file contains too many notes to display safely"
    err_Header:              string = "the file does not contain a valid Standard MIDI header"
    err_Track:               string = "the MIDI track chain ends before its declared track count"
    err_Event:               string = "a MIDI event ends outside its track"
}

private const FrenchStringsName = "lang/fr/scope.midi.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.midi.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the MIDI viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Counts tracks and notes in the active language, singular for one.
func trackCountText(count: u64)->String  => count == 1 ? String.from(texts().ui_OneTrack) : Format.toString(texts().ui_Tracks, count)
func noteCountText(count: u64)->String   => count == 1 ? String.from(texts().ui_OneNote) : Format.toString(texts().ui_Notes, count)
func changeCountText(count: u64)->String => count == 1 ? String.from(texts().ui_OneChange) : Format.toString(texts().ui_Changes, count)

// Names one way of labelling the pitches.
func pitchLabelText(mode: PitchLabelMode)->string => mode == .MidiNumber ? texts().ui_PitchMidiNumber : texts().ui_PitchScientific

// Names one width of the piano keyboard.
func keyboardWidthText(index: u32)->string
{
    switch index
    {
    case 0:  return texts().ui_KeyboardCompact
    case 1:  return texts().ui_KeyboardStandard
    default: return texts().ui_KeyboardWide
    }
}

// Registers this viewer's string table with the application.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.midi")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
