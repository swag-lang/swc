#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

// Each subtitle syntax shows the first decoded cue without source markup or later text.
#test
{
    let names     = ["srt/sample.srt", "vtt/field-notes.vtt", "ass/sample.ass"]
    let first     = ["The first caption.", "Good morning from North Basin; the boardwalk is clear today.", "The north gauge reads 1.42 metres."]
    let thumbnail = unwrap Captions.viewerPlugin().thumbnail
    for name, index in names
    {
        let fileName = scopeTestFixturePath(name)
        let track    = expect Captions.loadPreviewTrack(fileName)
        let cue      = Latin1.trim(track.cueContent(0))
        Swag.require(cue == first[index])
        let image = expect thumbnail(fileName, 96)
        Swag.require(image.isValid() and image.height == 72 and image.width == 96)
    }
}

// The encoding probe reads the same cue from UTF-16 as it does from ordinary UTF-8.
#test
{
    let path = Testing.tempFilePath("scope-encoded-subtitle-preview-", ".srt")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "1\n00:00:00,000 --> 00:00:01,000\nCafé on the ridge.\n", .Utf16Le, includeBom: true)
    let track = expect Captions.loadPreviewTrack(path)
    let cue   = Latin1.trim(track.cueContent(0))
    Swag.require(cue == "Café on the ridge.")
}

// An incomplete suffix past the input budget cannot replace the first complete cue.
#test
{
    let path = Testing.tempFilePath("scope-large-subtitle-preview-", ".srt")
    defer discard catch File.delete(path)
    var source: StrConv.StringBuilder
    source.appendString("2\r\n00:00:02,000 --> 00:00:03,000\r\nA complete earlier record.\r\n\r\n")
    source.appendString("1\r\n00:00:00,000 --> 00:00:01,000\r\n")
    let laterRecord = "The oversized record extends beyond the preview. "
    for _ in Captions.PreviewSourceLimit / laterRecord.count + 1
    {
        source.appendString(laterRecord)
    }

    discard expect File.writeAllText(path, source.moveToString())
    let track = expect Captions.loadPreviewTrack(path)
    let cue   = Latin1.trim(track.cueContent(0))
    Swag.require(cue == "A complete earlier record.")
}

// Damaged files and WebVTT metadata without a cue have no reader image.
#test
{
    let thumbnail = unwrap Captions.viewerPlugin().thumbnail
    let damaged   = Testing.tempFilePath("scope-damaged-subtitle-preview-", ".srt")
    let noCues    = Testing.tempFilePath("scope-empty-subtitle-preview-", ".vtt")
    defer discard catch File.delete(damaged)
    defer discard catch File.delete(noCues)
    discard expect File.writeAllText(damaged, "00:00:broken --> malformed\nA line without a usable time.\n")
    discard expect File.writeAllText(noCues, "WEBVTT\n\nNOTE Metadata without a cue.\n")
    let damagedImage = expect thumbnail(damaged, 96)
    let noCuesImage  = expect thumbnail(noCues, 96)
    Swag.require(not damagedImage.isValid() and not noCuesImage.isValid())
}
