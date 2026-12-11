#global internal
#global namespace Viewers.Captions

using Core, Pixel, Video

const PreviewSourceLimit       = 64 * 1024_u64
private const PreviewTextLimit = 4096_u64

// Reads complete leading records and uses the same timed-cue decoder as the reader.
func loadPreviewCue(fileName: string)->String fail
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

    let cue = Latin1.trim(track.cueContent(0))
    var end = Math.min(cue.count, PreviewTextLimit)
    while end and end < cue.count and (cue[end] & 0xC0) == 0x80
    {
        end -= 1
    }

    return String.from(cue[until end])
}

func loadThumbnail(fileName: string, maxSide: u32)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let cue = catch loadPreviewCue(fileName) { return {} }
    if cue.isEmpty()
    {
        return {}
    }

    var renderer = try ThumbnailRenderer.create()
    var image    = try renderer.renderContent("Subtitles", cue)
    let largest  = Math.max(image.width, image.height)
    if largest > maxSide
    {
        let scale = cast(f32, maxSide) / cast(f32, largest)
        image.resize(Math.max(1, cast(s32, cast(f32, image.width) * scale)),
                     Math.max(1, cast(s32, cast(f32, image.height) * scale)),
                     .Bilinear)
    }

    return Swag.isCancelled() ? Image{} : #move image
}
