#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Video, Audio, Viewers

// A renamed fast-start MP4 is chosen from its video track and presents a decoded frame.
#test
{
    Swag.require(Sound.acquireEngine(.NoSound))
    defer Sound.releaseEngine()
    let renamed = Testing.tempFilePath("scope-mp4-signature-", ".dat")
    defer discard catch File.delete(renamed)
    let encoded = expect File.readAllBytes(scopeTestDataPath("viewer.synthetic-field.mp4"))
    discard expect File.writeAllBytes(renamed, encoded.toSlice())
    Swag.require(encoded.count > 4096 and not Reader.canOpen(renamed))

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, renamed, false)
    defer host.shutdown()
    let choice = ref window.choices[window.activeChoiceIndex]
    Swag.require(choice.key == "video" and choice.source == .Content)
    let view = assume cast(*Film.Panel, window.currentView)
    view.autoPlayPending = false
    waitForVideoFrame(view)
    Swag.require(view.video.width() > 0 and view.video.height() > 0 and not view.hasFailure)
}
