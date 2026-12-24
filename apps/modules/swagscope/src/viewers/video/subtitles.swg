#global internal
#global namespace Viewers.Film

using Core, Pixel, Gui, Video, Audio

// Where the subtitles shown come from: none, a track of the container, or a sidecar file.
enum SubtitleSource
{
    Off
    Embedded
    Sidecar
}

// The typeface subtitles are drawn in.
enum SubtitleFont
{
    Sans
    Monospace
}

// The size of subtitle text, one of the steps the subtitle menu offers.
enum SubtitleSize
{
    Small
    Normal
    Large
    VeryLarge
}

// What keeps subtitle text readable over the picture.
enum SubtitleEffect
{
    Outline
    Shadow
    Background
    None
}

// Where subtitles sit over the picture.
enum SubtitlePosition
{
    Bottom
    Center
    Top
}

// The color of subtitle text.
enum SubtitleColor
{
    White
    Yellow
}

// Subtitle appearance, shared by every video and saved with the window state.
struct SubtitleSettings
{
    #[Properties.Name("Subtitle Font")]
    font: SubtitleFont
    #[Properties.Name("Subtitle Size")]
    size: SubtitleSize = .Normal
    #[Properties.Name("Subtitle Effect")]
    effect: SubtitleEffect
    #[Properties.Name("Subtitle Position")]
    position: SubtitlePosition
    #[Properties.Name("Subtitle Color")]
    color: SubtitleColor
}

var g_SubtitleSettings: SubtitleSettings

internal func addViewerOptions(grid: *PropertiesCtrl, section: string) => grid.addStruct(g_SubtitleSettings, section)

// Owns a manually loaded track until the video overlay accepts it, including cancelled loads.
#[Swag.NoCopy]
struct LoadedSubtitle
{
    #[Swag.Owns]
    track: maybe *Subtitle.Track
}

impl LoadedSubtitle
{
    func load(fileName: string)->LoadedSubtitle fail
    {
        return {try Subtitle.Track.loadOwned(fileName)}
    }

    mtd opDrop()
    {
        if .track
        {
            Subtitle.Track.destroy(.track)
        }
    }
}

// Replaces `result` with the cues showing at `seconds`, one per line, and returns the next time that text changes.
func subtitlePresentationAt(track: *const Subtitle.Track, seconds: f64, result: *String)->f64
{
    result.clear()
    var nextChange = Swag.F64.Inf
    for index in track.cueCount()
    {
        let start = track.cueStartTime(index)
        let end   = track.cueEndTime(index)
        if start > seconds
        {
            nextChange = Math.min(nextChange, start)
            break
        }

        if end <= seconds
        {
            continue
        }

        if not result.isEmpty()
        {
            result.append('\n'_rune)
        }

        deref result += track.cueContent(index)
        nextChange   = Math.min(nextChange, end)
    }

    return nextChange
}

func hasSubtitleExtension(fileName: string)->bool
{
    let extension = Path.extension(fileName) orelse ""
    return Utf8.compare(extension, ".srt", .Latin1NoCase) == 0 or
           Utf8.compare(extension, ".vtt", .Latin1NoCase) == 0 or
           Utf8.compare(extension, ".ass", .Latin1NoCase) == 0 or
           Utf8.compare(extension, ".ssa", .Latin1NoCase) == 0 or
           Utf8.compare(extension, ".lrc", .Latin1NoCase) == 0 or
           Utf8.compare(extension, ".sub", .Latin1NoCase) == 0
}

private func addSidecar(fileName: string, result: *Array!{*Subtitle.Track}) fail
{
    result.add(try Subtitle.Track.loadOwned(fileName))
}

// Finds VLC-style sidecars: `movie.srt`, `movie.en.srt`, and other dotted qualifiers.
func loadSidecars(fileName: string, result: *Array!{*Subtitle.Track})
    where ends result
{
    let folder = Path.directoryName(fileName)
    let stem   = Path.fileNameWithoutExtension(fileName)
    if not folder or not stem
    {
        return
    }

    let files = catch Directory.enumerateFiles(folder)
    {
        return
    }

    var candidates: Array!{String}
    for file in files where not file.isDirectory() and hasSubtitleExtension(file.fullName)
    {
        let candidate = Path.fileNameWithoutExtension(file.fullName)
        if not candidate or not Utf8.startsWith(candidate, stem, .Latin1NoCase)
        {
            continue
        }

        let exactName = Latin1.compare(candidate, stem, ignoreCase: true) == 0
        if not exactName and (candidate.count <= stem.count or candidate[stem.count] != '.')
        {
            continue
        }

        candidates.add(file.fullName)
    }

    // Sort paths before loading: subtitle tracks own their decoded cues and are moved only once.
    // The exact stem compares before every dotted qualifier, matching VLC's preferred sidecar
    // while keeping the language variants deterministic.
    candidates.sort(func(a, b) => Text.compareNames(a, b))
    for candidate in candidates
    {
        discard catch addSidecar(candidate.toString(), result)
    }
}
