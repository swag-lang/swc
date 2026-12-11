#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Video, Audio, Viewers

#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    for fixture in ["avi/sample.avi", "y4m/sample.y4m", "mkv/ffmpeg-h264-two-aac.mkv"]
    {
        let renamed = Testing.tempFilePath("scope-video-signature-", ".dat")
        defer discard catch File.delete(renamed)
        let encoded = expect File.readAllBytes(scopeTestFixturePath(fixture))
        discard expect File.writeAllBytes(renamed, encoded.toSlice())
        Swag.require(not Reader.canOpen(renamed))
        var format: StreamFormat
        Swag.require(Reader.tryDetectFormat(encoded.toSlice(), ref format))
        Swag.require(format.matches(fixture))
        var reader = expect Reader.openMemory("", encoded.toSlice(), pictureOnly: true)
        let frame  = expect reader.decodeFrame(0)
        Swag.require(frame.width > 0 and frame.height > 0, fixture)

        var host: Testing.HeadlessHost
        let window = framedViewerWindow(ref host, renamed, false)
        defer host.shutdown()
        let choice = ref window.choices[window.activeChoiceIndex]
        Swag.require(choice.key == "video" and choice.source == .Content, fixture)
        let view = assume cast(*Film.Panel, window.currentView)
        view.autoPlayPending = false
        waitForVideoFrame(view)
        Swag.require(view.video.width() > 0 and view.video.height() > 0 and not view.hasFailure, fixture)
    }

    Swag.require(not Reader.tryDetectFormat("RIFF0000WAVE"))
    Swag.require(not Reader.tryDetectFormat("YUV4MPEG2 notes about a new video\n"))
}
