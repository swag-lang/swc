#global internal
#global namespace Viewers.Captions

using Core, Gui, Pixel, Video

const PreviewSourceLimit       = 64 * 1024_u64

// Reads complete leading records and uses the same timed-cue decoder as the reader.
func loadPreviewTrack(fileName: string)->Subtitle.Track fail
{
    if Swag.isCancelled()
    {
        return {}
    }

    let truncated = (try File.info(fileName)).size > PreviewSourceLimit
    var source    = try Viewer.readTextPrefix(fileName, PreviewSourceLimit)
    if source.isEmpty() or Swag.isCancelled()
    {
        return {}
    }

    var endOfRecords = source.count
    if truncated
    {
        source.replace("\r\n", "\n")
        source.replace('\r'_rune, "\n")
        let extension = Path.lowercaseExtension(fileName)
        let separator = extension == ".srt" or extension == ".vtt" ? "\n\n" : "\n"
        let end       = Utf8.lastIndexOf(source, separator)
        if end == Swag.U64.Max
        {
            return {}
        }

        endOfRecords = end + separator.count
    }

    var track: Subtitle.Track
    try Subtitle.Track.decodeInto(ref track, fileName, source.toString()[until endOfRecords])
    if Swag.isCancelled()
    {
        return {}
    }

    return track
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    var colors: ThemeColors
    colors.setLight()
    return try renderThumbnail(fileName, maxSide, ref colors)
}

// Shows timed rows from the same cue track as the subtitle reader.
func renderThumbnail(fileName: string, side: u32, colors: *const ThemeColors)->Image fail
{
    let track = catch loadPreviewTrack(fileName) { return {} }
    if not side or not track.cueCount() or Swag.isCancelled()
    {
        return {}
    }

    const Width  = 480
    const Height = 360
    const Row    = 80.0
    var canvas   = try ImageCanvas.create(Width, Height)
    canvas.clear(colors.view_Bk)
    let painter  = ref canvas.painter
    let fonts    = painter.renderer().fontCache()
    let mono     = fonts.createFont(try embeddedTypeFace(true, .Regular), 13, .Bitmap)
    let words    = fonts.createFont(try embeddedTypeFace(false, .Regular), 17, .Bitmap)
    var format: RichStringFormat
    format.font.regular  = words
    format.palette       = [colors.text, colors.text, colors.text, colors.text]
    format.minLineHeight = 21
    format.maxLines      = 3
    format.flags         = .WordWrap | .Clip
    for index in Math.min(track.cueCount(), 4)
    {
        let y = 12 + cast(f32, index) * Row
        painter.drawString(12, y + 6, Format.toString("%", index + 1), mono, colors.faintText)
        painter.drawString(38, y + 6, clockText(track.cueStartTime(index)), mono, colors.softText)
        painter.drawString(38, y + 26, clockText(track.cueEndTime(index)), mono, colors.faintText)
        var cue: RichString = String.from(track.cueContent(index))
        painter.drawRichString({150, y + 4, Width - 162, Row - 10}, ref cue, format)
        painter.fillRect({12, y + Row - 1, Width - 24, 1}, colors.line)
    }

    return try finishReaderThumbnail(ref canvas, side)
}
