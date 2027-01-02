#global internal
#global namespace Viewers.Film

using Core, Gui, Audio

// Visible strings of the video viewer.
struct Texts
{
    ui_TipPlay:                string = "Play"                     // Tooltip while playback is stopped or paused.
    ui_TipPause:               string = "Pause"                    // Tooltip while playback is running.
    ui_TipStop:                string = "Stop"                     // Tooltip of the stop button.
    ui_TipSeek:                string = "Seek"                     // Tooltip of the playback timeline.
    ui_TipTracks:              string = "Audio and Subtitles"      // Tooltip of the track settings button.
    ui_TipOptions:             string = "Playback Options"         // Tooltip of the playback options button.
    cmd_Subtitles:             string = "Subtitles…"               // Lens command opening the subtitle choices.
    cmd_AudioTrack:            string = "Audio Track…"             // Lens command opening the sound track choices.
    cmd_Tracks:                string = "Audio and Subtitles…"     // Lens command opening the track settings.
    cmd_Speed:                 string = "Speed…"                   // Lens command opening the speeds on their chip.
    cmd_Program:               string = "Program…"                 // Lens command opening the programs of a multiplexed stream.
    ui_OptionProgram:          string = "Program"                  // Option choosing the program of a multiplexed stream.
    ui_ProgramNumber:          string = "Program %"                // Names one program by the number the stream gives it.
    ui_ProgramSounds:          string = "Sound tracks · %"         // Sound tracks a program declares.
    cmd_LoadSubtitles:         string = "Load Subtitles…"
    cmd_GoToTime:              string = "Go to Time…"
    cmd_GoToFrame:             string = "Go to Frame…"
    ui_TipTime:                string = "Go to Time…"
    cmd_CopyFrame:             string = "Copy Frame"
    cmd_SaveFrame:             string = "Save Frame…"
    cmd_InspectFrame:          string = "Inspect Displayed Frame…"
    ui_FrameRank:              string = "Frame % in presentation order"
    ui_FramePlaybackPts:       string = "Playback PTS · %{f6} s · % ticks at 1/% s"
    ui_FrameMediaPts:          string = "Media PTS · %{f6} s · % ticks at 1/% s"
    ui_FrameSyncSample:        string = "Container sync sample · %"
    ui_FrameTimingUnavailable: string = "Indexed frame timing is unavailable."
    ui_IsoBmffFileType:        string = "ISO-BMFF File Type"
    ui_IsoBmffMajorBrand:      string = "Major brand"
    ui_IsoBmffMinorVersion:    string = "Minor version"
    ui_IsoBmffBrands:          string = "Compatible brands"
    ui_IsoBmffNoBrands:        string = "None declared"
    ui_IsoBmffBrandsOmitted:   string = "Compatible brands omitted · %"
    ui_IsoBmffColor:           string = "ISO-BMFF Sample Entry Color"
    ui_IsoBmffColorKind:       string = "Color declaration"
    ui_AvcColor:               string = "Initial AVC Sequence Color"
    ui_AvcColorRange:          string = "Sample range"
    ui_AvcColorFull:           string = "Full"
    ui_AvcColorLimited:        string = "Limited"
    ui_AvcColorPrimaries:      string = "Primaries"
    ui_AvcColorTransfer:       string = "Transfer"
    ui_AvcColorMatrix:         string = "Matrix"
    ui_AvcColorUnspecified:    string = "Unspecified"
    ui_AvcColorNamedCode:      string = "% · H.273 %"
    ui_AvcColorCode:           string = "H.273 %"
    cmd_LoopStart:             string = "Start Loop Here"     // Lens command marking where the looped passage starts.
    cmd_LoopEnd:               string = "End Loop Here"       // Lens command marking where it ends, playback then repeating it.
    cmd_EditLoopRange:         string = "Edit Loop Range…"
    cmd_LoopClear:             string = "Stop Looping"           // Lens command removing the looped passage.
    ui_Loop:                   string = "loop %{f3}–%{f3} s"     // Looped passage in the footer: its start and end times.
    ui_SetLoopRange:           string = "Set Loop Range"
    ui_LoopRangeStart:         string = "A · Start"
    ui_LoopRangeEnd:           string = "B · End"
    ui_LoopRangeStartHelp:     string = "Enter seconds, mm:ss or hh:mm:ss. Fractions and signed offsets from the playhead are accepted."
    ui_LoopRangeEndHelp:       string = "Must be later than A and within the video."
    ui_LoopRangeDuration:      string = "Duration"
    ui_LoopRangeSeconds:       string = "%{f6} s"
    cmd_UndoSeek:              string = "Return Before Last Jump"
    cmd_RedoSeek:              string = "Return After Last Jump"
    cmd_Chapters:              string = "Chapters…"     // Lens command opening the chapter list.
    cmd_PreviousChapter:       string = "Previous Chapter"
    cmd_NextChapter:           string = "Next Chapter"
    ui_OptionChapters:         string = "Chapters"      // Option opening the chapter list, and its heading on the technical sheet.
    ui_OptionEdition:          string = "Edition"       // Option choosing among several chapter tables.
    ui_ChapterNumber:          string = "Chapter %"     // Fallback name for an untitled chapter.
    ui_EditionNumber:          string = "Edition %"     // Names one of several chapter tables.
    ui_ChapterCount:           string = "Count"
    ui_ChaptersSkipped:        string = "Chapters past the end were left out."
    ui_ChaptersOverlap:        string = "Some chapters overlap."
    ui_ChapterElsewhere:       string = "In another file: %"
    cmd_PlaybackHelp:          string = "Show Playback Shortcuts"
    ui_Go:                     string = "Go"
    ui_TimeHelp:               string = "Enter mm:ss or hh:mm:ss, or +30 / -10 seconds."
    ui_TimeError:              string = "Enter a time within this video: mm:ss, hh:mm:ss, or a signed number of seconds."
    ui_FrameRange:             string = "Enter a frame number from 1 to % in presentation order."
    ui_SubtitleLoadFailed:     string = "The subtitle file could not be loaded."
    ui_FrameCopyFailed:        string = "The picture could not be copied."
    ui_FrameSaveFailed:        string = "The frame could not be saved."
    ui_FrameSaved:             string = "Frame saved."
    ui_FramePng:               string = "PNG Image"
    hint_Pause:                string = "play or pause"
    hint_Seek:                 string = "10 seconds"
    ui_OptionSpeed:            string = "Speed"                    // Option choosing the playback rate.
    ui_OptionAudio:            string = "Audio Track"              // Option choosing the sound track.
    ui_OptionSubtitles:        string = "Subtitles"                // Option choosing and styling the subtitles.
    ui_PictureTrackNumber:     string = "Picture %"                // Fallback name for an unnamed picture track.
    ui_TrackId:                string = "ID %"                     // Identity the container gives a track.
    ui_TrackDefault:           string = "default"                  // The container marks the track as the one to play.
    ui_TrackForced:            string = "forced"                   // The container marks the track as always shown.
    ui_AudioTrackNumber:       string = "Audio %"                  // Fallback name for an unnamed sound track.
    ui_AudioTrackLang:         string = "(%)"                      // A sound-track language, written after its name.
    ui_AudioDetails:           string = "% · % ch · %{f1} kHz"     // Encoding, channel count, and sample rate of a sound track among the choices.
    ui_SubtitleOff:            string = "Off"                      // Disables subtitle presentation.
    ui_SubtitleTrackNumber:    string = "Subtitle %"               // Fallback name for an unnamed subtitle track.
    ui_SubtitleTrackLang:      string = "(%)"                      // A subtitle-track language, written after its name.
    ui_SubtitleEmbedded:       string = "Embedded"                 // Where a subtitle track comes from: the film itself.
    ui_SubtitleSidecar:        string = "External File"            // Where a subtitle track comes from: a file beside the film.
    ui_SubtitleAppearance:     string = "Appearance"               // Heading of the subtitle style options.
    ui_SubtitleFont:           string = "Font"                     // Subtitle font option.
    ui_SubtitleFontSans:       string = "System Sans Serif"        // Proportional subtitle font.
    ui_SubtitleFontMono:       string = "Monospace"                // Fixed-width subtitle font.
    ui_SubtitleSize:           string = "Text Size"                // Subtitle size submenu.
    ui_SubtitleSizeSmall:      string = "Small"
    ui_SubtitleSizeNormal:     string = "Normal"
    ui_SubtitleSizeLarge:      string = "Large"
    ui_SubtitleSizeVeryLarge:  string = "Very Large"
    ui_SubtitleEffect:         string = "Readability"     // Subtitle readability-effect submenu.
    ui_SubtitleEffectOutline:  string = "Outline"
    ui_SubtitleEffectShadow:   string = "Shadow"
    ui_SubtitleEffectBackdrop: string = "Background"
    ui_SubtitleEffectNone:     string = "None"
    ui_SubtitlePosition:       string = "Position"
    ui_SubtitlePositionBottom: string = "Bottom"
    ui_SubtitlePositionCenter: string = "Center"
    ui_SubtitlePositionTop:    string = "Top"
    ui_SubtitleColor:          string = "Text Color"
    ui_SubtitleColorWhite:     string = "White"
    ui_SubtitleColorYellow:    string = "Yellow"
    ui_SubtitleDelay:          string = "Earlier (+)"
    ui_SubtitleDelayReset:     string = "Reset Delay"
    ui_ObstacleCodec:          string = "no decoder"     // Why a sound track of the film cannot be heard.
    ui_ObstacleSetup:          string = "no decoder setup in the file"
    ui_ObstaclePacking:        string = "unsupported packing"
    ui_ObstacleProtection:     string = "encrypted"
    ui_ObstacleDisabled:       string = "disabled in the file"
    ui_ObstacleData:           string = "nothing readable"
    err_AudioTrack:            string = "video audio-track index exceeds the track count"     // Diagnostics of a video that cannot play.
    err_AudioEngine:           string = "cannot create the audio engine for video playback"
    ui_Name:                   string = "Video"
}

private const FrenchStringsName = "lang/fr/scope.video.tweak"
private const FrenchStrings     = #include("../../../datas/lang/fr/scope.video.tweak")

private var g_Texts: Gui.TextTable!{Texts}

// Returns the visible strings of the video viewer in the active language.
func texts()->*const Texts => g_Texts.values()

// Names one program of a multiplexed stream.
func programTitle(number: u32)->String => Format.toString(texts().ui_ProgramNumber, number)

// Names one sound track, with its language when the file declares one.
func audioTrackName(index: u32, sound: *const Audio.SoundFile)->String
{
    var result = audioTrackTitle(index, sound)
    result += audioTrackLanguage(sound)
    return result
}

// Returns the name of a sound track without its language: the one it carries, or its number.
func audioTrackTitle(index: u32, sound: *const Audio.SoundFile)->String
{
    if sound.displayName().count
    {
        return String.from(sound.displayName())
    }

    return Format.toString(texts().ui_AudioTrackNumber, index + 1)
}

// Returns the language of a sound track as it is written after its name, or empty for none.
func audioTrackLanguage(sound: *const Audio.SoundFile)->String
{
    var result: #returntype
    if sound.language().count and sound.language() != "und"
    {
        result += " "
        result += Format.toString(texts().ui_AudioTrackLang, sound.language())
    }

    return result
}

// Names a subtitle syntax the way its specification spells it.
func subtitleFormatText(format: Video.Subtitle.Format)->string
{
    switch #complete format
    {
    case .SubRip:          return "SubRip"
    case .WebVtt:          return "WebVTT"
    case .SubStationAlpha: return "SubStation Alpha"
    case .Lyric:           return "LRC"
    case .MicroDvd:        return "MicroDVD"
    case .MatroskaText:    return "Matroska"
    case .TimedText:       return "MP4 timed text"
    case .Ttml:            return "TTML"
    case .ClosedCaption:   return "Closed captions"
    case .Teletext:        return "Teletext"
    }
}

func subtitleFormatText(format: Video.Subtitle.PictureFormat)->string
{
    switch #complete format
    {
    case .Pgs:    return "PGS"
    case .VobSub: return "VobSub"
    case .Dvb:    return "DVB"
    }
}

// Says why a track of the film does not play.
func obstacleText(obstacle: Video.TrackObstacle)->string
{
    switch #complete obstacle
    {
    case .None, .Unselected: return ""
    case .Codec:             return texts().ui_ObstacleCodec
    case .Setup:             return texts().ui_ObstacleSetup
    case .Packing:           return texts().ui_ObstaclePacking
    case .Protection:        return texts().ui_ObstacleProtection
    case .Disabled:          return texts().ui_ObstacleDisabled
    case .Data:              return texts().ui_ObstacleData
    }
}

// Describes a sound track on its row among the choices: its encoding, channels and rate.
func audioDetailsText(sound: *const Audio.SoundFile)->String => Format.toString(texts().ui_AudioDetails, Sound.encodingText(sound.sampleEncoding()), sound.numChannels(), cast(f64, sound.sampleRateHz()) / 1_000.0)

// Returns the name of a subtitle track without its language: the one it carries, or its number.
func subtitleTrackTitle(index: u32, name: string)->String
{
    if name.count
    {
        return String.from(name)
    }

    return Format.toString(texts().ui_SubtitleTrackNumber, index + 1)
}

// Returns the language of a subtitle track as it is written after its name, or empty for none.
func subtitleTrackLanguage(language: string)->String
{
    var result: #returntype
    if language.count and language != "und"
    {
        result += " "
        result += Format.toString(texts().ui_SubtitleTrackLang, language)
    }

    return result
}

// Names each subtitle style in the language of the interface.
func subtitleFontText(font: SubtitleFont)->string
{
    switch #complete font
    {
    case .Sans:      return texts().ui_SubtitleFontSans
    case .Monospace: return texts().ui_SubtitleFontMono
    }
}

func subtitleSizeText(size: SubtitleSize)->string
{
    switch #complete size
    {
    case .Small:     return texts().ui_SubtitleSizeSmall
    case .Normal:    return texts().ui_SubtitleSizeNormal
    case .Large:     return texts().ui_SubtitleSizeLarge
    case .VeryLarge: return texts().ui_SubtitleSizeVeryLarge
    }
}

func subtitleEffectText(effect: SubtitleEffect)->string
{
    switch #complete effect
    {
    case .Outline:    return texts().ui_SubtitleEffectOutline
    case .Shadow:     return texts().ui_SubtitleEffectShadow
    case .Background: return texts().ui_SubtitleEffectBackdrop
    case .None:       return texts().ui_SubtitleEffectNone
    }
}

func subtitlePositionText(position: SubtitlePosition)->string
{
    switch #complete position
    {
    case .Bottom: return texts().ui_SubtitlePositionBottom
    case .Center: return texts().ui_SubtitlePositionCenter
    case .Top:    return texts().ui_SubtitlePositionTop
    }
}

func subtitleColorText(color: SubtitleColor)->string
{
    switch #complete color
    {
    case .White:  return texts().ui_SubtitleColorWhite
    case .Yellow: return texts().ui_SubtitleColorYellow
    }
}

// Registers this viewer's string table with the application.
func registerTexts(app: *Application)
    where ends app
{
    app.resources.addEmbedded(FrenchStringsName, FrenchStrings)
    Gui.registerStrings!{Texts}(ref g_Texts, "scope.video")
}

#run
{
    expect Gui.validateStrings!{Texts}(cast(string, FrenchStrings), requireComplete: true)
}
